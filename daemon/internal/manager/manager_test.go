package manager

import (
	"context"
	"errors"
	"io"
	"net/netip"
	"sync"
	"testing"
	"time"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
	"vpnclient/daemon/internal/configbuilder"
	"vpnclient/daemon/internal/engine"
	"vpnclient/daemon/internal/logbuf"
)

// fakeEngine отдаёт результаты запуска и проверок из очередей.
// Когда очередь пуста, используется последнее значение.
type fakeEngine struct {
	mu      sync.Mutex
	starts  []error
	checks  []error
	started int
	closed  int
}

func (e *fakeEngine) Start([]byte, string) (engine.Instance, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	err := pop(&e.starts)
	if err != nil {
		return nil, err
	}
	e.started++
	return &fakeInstance{e: e}, nil
}

func (e *fakeEngine) setChecks(errs ...error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.checks = errs
}

func pop(q *[]error) error {
	if len(*q) == 0 {
		return nil
	}
	err := (*q)[0]
	if len(*q) > 1 {
		*q = (*q)[1:]
	}
	return err
}

type fakeInstance struct{ e *fakeEngine }

func (i *fakeInstance) HealthCheck(time.Duration, string) error {
	i.e.mu.Lock()
	defer i.e.mu.Unlock()
	return pop(&i.e.checks)
}

func (i *fakeInstance) Close() error {
	i.e.mu.Lock()
	defer i.e.mu.Unlock()
	i.e.closed++
	return nil
}

type fakeKS struct {
	mu         sync.Mutex
	enabled    bool
	err        error
	disableErr error
}

func (k *fakeKS) Enable(bool, configbuilder.Coexistence) error {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.err != nil {
		return k.err
	}
	k.enabled = true
	return nil
}

func (k *fakeKS) Disable() error {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.disableErr != nil {
		return k.disableErr
	}
	k.enabled = false
	return nil
}

func (k *fakeKS) isEnabled() bool {
	k.mu.Lock()
	defer k.mu.Unlock()
	return k.enabled
}

var fastTimings = Timings{
	CheckInterval: 5 * time.Millisecond,
	CheckTimeout:  time.Millisecond,
	FailThreshold: 2,
	BackoffMin:    time.Millisecond,
	BackoffMax:    4 * time.Millisecond,
}

func newTestManager(e *fakeEngine, ks *fakeKS) *Manager {
	buf := logbuf.New(64)
	buf.SetOutput(io.Discard)
	m := New(e, ks, buf, fastTimings, configbuilder.Coexistence{})
	m.lookupIP = func(context.Context, string, string) ([]netip.Addr, error) {
		return []netip.Addr{netip.MustParseAddr("192.0.2.1")}, nil
	}
	m.dnsInterfaces = func(context.Context) []*vpnv1.DNSInterface { return nil }
	return m
}

var profile = &vpnv1.Profile{Id: "p1", Server: "example.com", Port: 443,
	Protocol: &vpnv1.Profile_Vless{Vless: &vpnv1.Vless{Uuid: "b831381d-6324-4d53-ad4f-8cda48b30811"}}}

// waitState ждёт состояние, собирая все промежуточные.
func waitState(t *testing.T, ch <-chan *vpnv1.Status, want vpnv1.State) (*vpnv1.Status, []vpnv1.State) {
	t.Helper()
	var seen []vpnv1.State
	timeout := time.After(2 * time.Second)
	for {
		select {
		case st := <-ch:
			seen = append(seen, st.State)
			if st.State == want {
				return st, seen
			}
		case <-timeout:
			t.Fatalf("timeout waiting for %s, seen %v", want, seen)
		}
	}
}

func TestConnectDisconnect(t *testing.T) {
	e, ks := &fakeEngine{}, &fakeKS{}
	m := newTestManager(e, ks)
	ch, cancel := m.Subscribe()
	defer cancel()

	if err := m.Connect(context.Background(), profile, &vpnv1.ConnectionSettings{KillSwitch: true}); err != nil {
		t.Fatal(err)
	}
	st, _ := waitState(t, ch, vpnv1.State_STATE_CONNECTED)
	if st.ConnectedSince == nil || st.ProfileId != "p1" || !st.KillSwitchActive {
		t.Errorf("unexpected status: %v", st)
	}
	if !ks.isEnabled() {
		t.Error("kill switch must be enabled while connected")
	}

	m.Disconnect()
	st = m.Status()
	if st.State != vpnv1.State_STATE_DISCONNECTED || st.KillSwitchActive || ks.isEnabled() {
		t.Errorf("unexpected status after disconnect: %v", st)
	}
	if e.started != e.closed {
		t.Errorf("instances leaked: started %d, closed %d", e.started, e.closed)
	}
}

func TestCoexistenceOwnsFirewallAndDNSPreflight(t *testing.T) {
	e, ks := &fakeEngine{}, &fakeKS{}
	m := newTestManager(e, ks)
	m.coexistence = configbuilder.Coexistence{Links: []configbuilder.ExternalVPN{
		{Interface: "wg-work", Networks: []netip.Prefix{netip.MustParsePrefix("10.20.0.0/24")}},
	}}
	m.lookupIP = func(context.Context, string, string) ([]netip.Addr, error) {
		return nil, errors.New("system DNS unusable")
	}
	ch, cancel := m.Subscribe()
	defer cancel()
	t.Cleanup(func() { _ = m.Disconnect() })
	if err := m.Connect(context.Background(), profile, nil); err != nil {
		t.Fatal(err)
	}
	st, _ := waitState(t, ch, vpnv1.State_STATE_CONNECTED)
	if st.KillSwitchActive || !ks.isEnabled() {
		t.Fatal("only coexistence filtering should be active")
	}
	if err := m.Disconnect(); err != nil || ks.isEnabled() {
		t.Fatalf("firewall must be removed after disconnect: %v", err)
	}
}

func TestDisconnectReportsKillSwitchFailureAndAllowsRetry(t *testing.T) {
	disableErr := errors.New("nft failed")
	ks := &fakeKS{disableErr: disableErr}
	m := newTestManager(&fakeEngine{}, ks)
	if err := m.Connect(context.Background(), profile, &vpnv1.ConnectionSettings{KillSwitch: true}); err != nil {
		t.Fatal(err)
	}

	if err := m.Disconnect(); !errors.Is(err, disableErr) {
		t.Fatalf("Disconnect() = %v, want %v", err, disableErr)
	}
	st := m.Status()
	if st.State != vpnv1.State_STATE_DISCONNECTED || !st.KillSwitchActive || st.LastError == nil {
		t.Fatalf("unexpected status after failed cleanup: %v", st)
	}

	ks.mu.Lock()
	ks.disableErr = nil
	ks.mu.Unlock()
	if err := m.Disconnect(); err != nil {
		t.Fatal(err)
	}
	if st := m.Status(); st.KillSwitchActive || st.LastError != nil {
		t.Fatalf("unexpected status after retry: %v", st)
	}
}

func TestDNSPreflightFailureLeavesTunnelAndKillSwitchOff(t *testing.T) {
	e := &fakeEngine{}
	ks := &fakeKS{}
	m := newTestManager(e, ks)
	m.lookupIP = func(_ context.Context, family, host string) ([]netip.Addr, error) {
		if family != "ip4" || host != profile.Server {
			t.Fatalf("lookup(%q, %q)", family, host)
		}
		return nil, context.DeadlineExceeded
	}
	m.dnsInterfaces = func(context.Context) []*vpnv1.DNSInterface {
		return []*vpnv1.DNSInterface{{Name: "wg0", Servers: []string{"192.0.2.53"}, Wireguard: true}}
	}
	if err := m.Connect(context.Background(), profile, &vpnv1.ConnectionSettings{KillSwitch: true, AutoReconnect: true}); err != nil {
		t.Fatal(err)
	}
	st := m.Status()
	if st.State != vpnv1.State_STATE_DISCONNECTED || st.GetLastError().GetCode() != vpnv1.ErrorCode_ERROR_CODE_DNS_RESOLVE {
		t.Fatalf("unexpected status: %v", st)
	}
	dns := st.GetLastError().GetDnsDiagnostic()
	if !dns.GetBeforeTunnel() || len(dns.GetInterfaces()) != 1 || !dns.Interfaces[0].Wireguard {
		t.Fatalf("unexpected diagnostic: %v", dns)
	}
	if ks.isEnabled() || m.session != nil {
		t.Fatal("preflight failure started a session or enabled the kill switch")
	}
}

func TestDNSFailureAfterPreflightIsReportedDuringConnection(t *testing.T) {
	e := &fakeEngine{checks: []error{errors.New("lookup VPN server: context deadline exceeded")}}
	m := newTestManager(e, &fakeKS{})
	updates, closeUpdates := m.Subscribe()
	defer closeUpdates()
	if err := m.Connect(context.Background(), profile, nil); err != nil {
		t.Fatal(err)
	}
	waitState(t, updates, vpnv1.State_STATE_CONNECTING)
	st, _ := waitState(t, updates, vpnv1.State_STATE_DISCONNECTED)
	if dns := st.GetLastError().GetDnsDiagnostic(); dns == nil || dns.BeforeTunnel {
		t.Fatalf("unexpected DNS stage: %v", st)
	}
}

func TestInvalidProfile(t *testing.T) {
	m := newTestManager(&fakeEngine{}, &fakeKS{})
	err := m.Connect(context.Background(), &vpnv1.Profile{Server: "example.com", Port: 443}, nil)
	if !errors.Is(err, ErrInvalidProfile) {
		t.Fatalf("want ErrInvalidProfile, got %v", err)
	}
	st := m.Status()
	if st.State != vpnv1.State_STATE_DISCONNECTED ||
		st.LastError.GetCode() != vpnv1.ErrorCode_ERROR_CODE_INVALID_PROFILE {
		t.Errorf("unexpected status: %v", st)
	}
}

func TestFailureWithoutAutoReconnect(t *testing.T) {
	e, ks := &fakeEngine{starts: []error{errors.New("dial tcp: connection refused")}}, &fakeKS{}
	m := newTestManager(e, ks)
	ch, cancel := m.Subscribe()
	defer cancel()

	m.Connect(context.Background(), profile, &vpnv1.ConnectionSettings{KillSwitch: true})
	waitState(t, ch, vpnv1.State_STATE_CONNECTING)
	st, _ := waitState(t, ch, vpnv1.State_STATE_DISCONNECTED)
	if st.LastError.GetCode() != vpnv1.ErrorCode_ERROR_CODE_SERVER_UNREACHABLE {
		t.Errorf("unexpected error: %v", st.LastError)
	}
	if ks.isEnabled() {
		t.Error("kill switch must be disabled after fatal failure")
	}
}

func TestAutoReconnectAfterStartFailures(t *testing.T) {
	fail := errors.New("tls: handshake failure")
	e, ks := &fakeEngine{starts: []error{fail, fail, nil}}, &fakeKS{}
	m := newTestManager(e, ks)
	ch, cancel := m.Subscribe()
	defer cancel()

	m.Connect(context.Background(), profile, &vpnv1.ConnectionSettings{KillSwitch: true, AutoReconnect: true})
	st, seen := waitState(t, ch, vpnv1.State_STATE_RECONNECTING)
	if st.LastError.GetCode() != vpnv1.ErrorCode_ERROR_CODE_HANDSHAKE || !st.KillSwitchActive {
		t.Errorf("unexpected status while reconnecting: %v (seen %v)", st, seen)
	}
	st, _ = waitState(t, ch, vpnv1.State_STATE_CONNECTED)
	if st.LastError != nil || st.ReconnectAttempt != 0 {
		t.Errorf("error must be cleared after reconnect: %v", st)
	}
	m.Disconnect()
}

func TestWatchdogReconnects(t *testing.T) {
	e, ks := &fakeEngine{}, &fakeKS{}
	m := newTestManager(e, ks)
	ch, cancel := m.Subscribe()
	defer cancel()

	m.Connect(context.Background(), profile, &vpnv1.ConnectionSettings{AutoReconnect: true})
	waitState(t, ch, vpnv1.State_STATE_CONNECTED)

	// Две проваленные проверки подряд → переподключение, затем снова успех.
	lost := errors.New("i/o timeout")
	e.setChecks(lost, lost, nil)
	waitState(t, ch, vpnv1.State_STATE_RECONNECTING)
	waitState(t, ch, vpnv1.State_STATE_CONNECTED)
	m.Disconnect()
	if e.started < 2 || e.started != e.closed {
		t.Errorf("started %d, closed %d", e.started, e.closed)
	}
}

func TestWakeRestartsTunnel(t *testing.T) {
	e := &fakeEngine{}
	m := newTestManager(e, &fakeKS{})
	m.timings.CheckInterval = time.Hour
	ch, cancel := m.Subscribe()
	defer cancel()

	m.Connect(context.Background(), profile, &vpnv1.ConnectionSettings{})
	waitState(t, ch, vpnv1.State_STATE_CONNECTED)
	m.Wake()
	st, _ := waitState(t, ch, vpnv1.State_STATE_RECONNECTING)
	if st.LastError != nil {
		t.Errorf("wake is not an error: %v", st.LastError)
	}
	waitState(t, ch, vpnv1.State_STATE_CONNECTED)
	m.Disconnect()
	if e.started != 2 {
		t.Errorf("want 2 engine starts, got %d", e.started)
	}
}

func TestKillSwitchFailureAbortsConnect(t *testing.T) {
	e := &fakeEngine{}
	m := newTestManager(e, &fakeKS{err: errors.New("nft not found")})
	if err := m.Connect(context.Background(), profile, &vpnv1.ConnectionSettings{KillSwitch: true}); err == nil {
		t.Fatal("want error")
	}
	if st := m.Status(); st.State != vpnv1.State_STATE_DISCONNECTED || st.LastError == nil {
		t.Errorf("unexpected status: %v", st)
	}
	if e.started != 0 {
		t.Error("engine must not start without kill switch")
	}
}

func TestReconnectToAnotherProfile(t *testing.T) {
	e := &fakeEngine{}
	m := newTestManager(e, &fakeKS{})
	ch, cancel := m.Subscribe()
	defer cancel()

	m.Connect(context.Background(), profile, nil)
	waitState(t, ch, vpnv1.State_STATE_CONNECTED)
	other := &vpnv1.Profile{Id: "p2", Server: "203.0.113.1", Port: 443,
		Protocol: &vpnv1.Profile_Hysteria2{Hysteria2: &vpnv1.Hysteria2{Password: "x"}}}
	m.Connect(context.Background(), other, nil)
	st, _ := waitState(t, ch, vpnv1.State_STATE_CONNECTED)
	if st.ProfileId != "p2" {
		t.Errorf("want p2, got %s", st.ProfileId)
	}
	m.Disconnect()
	if e.started != 2 || e.closed != 2 {
		t.Errorf("started %d, closed %d", e.started, e.closed)
	}
}

func TestBackoff(t *testing.T) {
	got := []time.Duration{}
	for i := 1; i <= 7; i++ {
		got = append(got, backoff(i, time.Second, 30*time.Second))
	}
	want := []time.Duration{1, 2, 4, 8, 16, 30, 30}
	for i := range want {
		if got[i] != want[i]*time.Second {
			t.Fatalf("backoff = %v", got)
		}
	}
}
