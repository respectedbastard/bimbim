// Package manager реализует автомат состояний подключения: запуск движка,
// проверку доступности, переподключение с backoff и управление kill switch.
//
// Kill switch (если включён в настройках) активируется после предварительной
// DNS-проверки, остаётся включённым при переподключении и снимается
// при Disconnect или фатальной ошибке.
package manager

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"reflect"
	"strings"
	"sync"
	"time"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
	"vpnclient/daemon/internal/configbuilder"
	"vpnclient/daemon/internal/engine"
	"vpnclient/daemon/internal/logbuf"
	"vpnclient/daemon/internal/netdiagnostics"
)

type KillSwitch interface {
	Enable(full bool, coexistence configbuilder.Coexistence) error
	Disable() error
}

type Timings struct {
	// Как часто проверять туннель в состоянии CONNECTED.
	CheckInterval time.Duration
	CheckTimeout  time.Duration
	// Сколько проверок подряд должно провалиться, чтобы переподключиться.
	FailThreshold int
	BackoffMin    time.Duration
	BackoffMax    time.Duration
}

var DefaultTimings = Timings{
	CheckInterval: 10 * time.Second,
	CheckTimeout:  8 * time.Second,
	FailThreshold: 2,
	BackoffMin:    time.Second,
	BackoffMax:    30 * time.Second,
}

type Manager struct {
	engine        engine.Engine
	ks            KillSwitch
	log           *logbuf.Buffer
	timings       Timings
	coexistence   configbuilder.Coexistence
	lookupIP      func(context.Context, string, string) ([]netip.Addr, error)
	dnsInterfaces func(context.Context) []*vpnv1.DNSInterface

	// ops сериализует Connect/Disconnect: пока одна операция ждёт остановки
	// сессии с отпущенным mu, другая не должна вклиниться.
	ops            sync.Mutex
	mu             sync.Mutex
	status         *vpnv1.Status
	subs           map[chan *vpnv1.Status]struct{}
	session        *session
	ksActive       bool
	firewallActive bool
	firewallRules  configbuilder.Coexistence
}

type session struct {
	cancel context.CancelFunc
	done   chan struct{}
	wake   chan struct{}
}

func New(e engine.Engine, ks KillSwitch, log *logbuf.Buffer, t Timings, coexistence configbuilder.Coexistence) *Manager {
	return &Manager{
		engine:        e,
		ks:            ks,
		log:           log,
		timings:       t,
		coexistence:   coexistence,
		lookupIP:      net.DefaultResolver.LookupNetIP,
		dnsInterfaces: netdiagnostics.DNSInterfaces,
		status:        &vpnv1.Status{State: vpnv1.State_STATE_DISCONNECTED},
		subs:          make(map[chan *vpnv1.Status]struct{}),
	}
}

// ErrInvalidProfile возвращается, если профиль или настройки некорректны.
var ErrInvalidProfile = configbuilder.ErrInvalidProfile

// Connect поднимает туннель (или переключает его на новый профиль).
// После предварительной DNS-проверки запускает движок асинхронно.
// Ошибки DNS и дальнейший ход подключения видны в статусе.
func (m *Manager) Connect(ctx context.Context, p *vpnv1.Profile, s *vpnv1.ConnectionSettings) error {
	if s == nil {
		s = &vpnv1.ConnectionSettings{}
	}
	coexistence, err := configbuilder.ResolveCoexistence(s.Coexistence, m.coexistence)
	var config []byte
	if err == nil {
		config, err = configbuilder.BuildWithCoexistence(p, s, coexistence)
	}
	if err != nil {
		m.log.Errorf("connect rejected: %v", err)
		m.update(func(st *vpnv1.Status) {
			st.LastError = &vpnv1.Error{Code: vpnv1.ErrorCode_ERROR_CODE_INVALID_PROFILE, Message: err.Error()}
		})
		return err
	}
	checkURL := s.HealthCheckUrl
	if checkURL == "" {
		checkURL = configbuilder.DefaultCheckURL
	}

	m.ops.Lock()
	defer m.ops.Unlock()
	m.mu.Lock()
	defer m.mu.Unlock()

	// With coexistence the engine resolves the server using its own bootstrap
	// DNS. The OS resolver can still have multiple VPNs configured as default.
	if m.session == nil && !m.firewallActive && !coexistence.Enabled() {
		m.mu.Unlock()
		dnsErr := m.checkServerDNS(ctx, p.Server, s.Ipv6)
		m.mu.Lock()
		if err := ctx.Err(); err != nil {
			return err
		}
		if dnsErr != nil {
			m.log.Errorf("DNS preflight failed: %s", dnsErr.Message)
			m.setLocked(&vpnv1.Status{State: vpnv1.State_STATE_DISCONNECTED, ProfileId: p.Id, LastError: dnsErr})
			return nil
		}
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	m.stopSessionLocked()

	m.log.Infof("connecting to profile %s (%s:%d)", p.Id, p.Server, p.Port)
	m.setLocked(&vpnv1.Status{State: vpnv1.State_STATE_CONNECTING, ProfileId: p.Id})
	if err := m.setFirewallLocked(s.KillSwitch, coexistence); err != nil {
		// Пользователь просил гарантию от утечек, а дать её мы не можем.
		m.setLocked(&vpnv1.Status{
			State: vpnv1.State_STATE_DISCONNECTED, ProfileId: p.Id,
			LastError: &vpnv1.Error{Code: vpnv1.ErrorCode_ERROR_CODE_INTERNAL, Message: "kill switch: " + err.Error()},
		})
		return err
	}
	if coexistence.Enabled() {
		m.log.Infof("VPN coexistence enabled (%d links, %d endpoints)", len(coexistence.Links), len(coexistence.Endpoints))
	}

	sessionCtx, cancel := context.WithCancel(context.Background())
	sess := &session{cancel: cancel, done: make(chan struct{}), wake: make(chan struct{}, 1)}
	m.session = sess
	go func() {
		defer close(sess.done)
		m.run(sessionCtx, sess, p.Id, config, checkURL, s.AutoReconnect)
	}()
	return nil
}

// checkServerDNS checks only resolution. The engine resolves the address again
// when it connects, since the DNS environment can change after the TUN starts.
func (m *Manager) checkServerDNS(ctx context.Context, host string, ipv6 bool) *vpnv1.Error {
	host = strings.TrimSpace(host)
	if _, err := netip.ParseAddr(host); err == nil {
		return nil
	}
	family := "ip4"
	if ipv6 {
		family = "ip"
	}
	lookupCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	addresses, err := m.lookupIP(lookupCtx, family, host)
	if err == nil && len(addresses) != 0 {
		return nil
	}
	if err == nil {
		err = errors.New("DNS returned no addresses")
	}
	return m.dnsError(ctx, err, true)
}

func (m *Manager) dnsError(ctx context.Context, err error, beforeTunnel bool) *vpnv1.Error {
	infoCtx, cancel := context.WithTimeout(ctx, time.Second)
	defer cancel()
	return &vpnv1.Error{
		Code:          vpnv1.ErrorCode_ERROR_CODE_DNS_RESOLVE,
		Message:       err.Error(),
		DnsDiagnostic: &vpnv1.DNSDiagnostic{BeforeTunnel: beforeTunnel, Interfaces: m.dnsInterfaces(infoCtx)},
	}
}

// Disconnect опускает туннель и снимает kill switch.
func (m *Manager) Disconnect() error {
	m.ops.Lock()
	defer m.ops.Unlock()
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session == nil && !m.firewallActive {
		return nil
	}
	m.log.Infof("disconnecting")
	profileID := m.status.ProfileId
	m.setLocked(&vpnv1.Status{State: vpnv1.State_STATE_DISCONNECTING, ProfileId: profileID, KillSwitchActive: m.ksActive})
	m.stopSessionLocked()

	err := m.setFirewallLocked(false, configbuilder.Coexistence{})
	st := &vpnv1.Status{State: vpnv1.State_STATE_DISCONNECTED, ProfileId: profileID, KillSwitchActive: m.ksActive}
	if err != nil {
		m.log.Errorf("disable kill switch: %v", err)
		st.LastError = &vpnv1.Error{Code: vpnv1.ErrorCode_ERROR_CODE_INTERNAL, Message: "disable kill switch: " + err.Error()}
	}
	m.setLocked(st)
	return err
}

// Wake сообщает о выходе из сна: туннель перезапускается без ожидания проверок.
func (m *Manager) Wake() {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session != nil {
		select {
		case m.session.wake <- struct{}{}:
		default:
		}
	}
}

func (m *Manager) Status() *vpnv1.Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return proto.Clone(m.status).(*vpnv1.Status)
}

// Subscribe возвращает канал, в который сразу приходит текущий статус,
// а затем каждое изменение. Медленный подписчик получает только последний статус.
func (m *Manager) Subscribe() (<-chan *vpnv1.Status, func()) {
	m.mu.Lock()
	defer m.mu.Unlock()
	ch := make(chan *vpnv1.Status, 1)
	ch <- proto.Clone(m.status).(*vpnv1.Status)
	m.subs[ch] = struct{}{}
	return ch, func() {
		m.mu.Lock()
		defer m.mu.Unlock()
		if _, ok := m.subs[ch]; ok {
			delete(m.subs, ch)
			close(ch)
		}
	}
}

func (m *Manager) run(ctx context.Context, sess *session, profileID string, config []byte, checkURL string, autoReconnect bool) {
	attempt := 0
	for {
		instance, err := m.engine.Start(config, configbuilder.ProxyTag)
		if err == nil {
			err = instance.HealthCheck(m.timings.CheckTimeout, checkURL)
		}
		woke := false
		if err == nil {
			attempt = 0
			m.log.Infof("connected")
			m.update(func(st *vpnv1.Status) {
				st.State = vpnv1.State_STATE_CONNECTED
				st.ConnectedSince = timestamppb.Now()
				st.LastError = nil
				st.ReconnectAttempt = 0
			})
			err, woke = m.watch(ctx, sess, instance, checkURL)
		}
		if instance != nil {
			instance.Close()
		}
		if ctx.Err() != nil {
			return
		}

		var lastErr *vpnv1.Error
		if woke {
			m.log.Infof("system resumed, restarting tunnel")
		} else {
			code := Classify(err)
			lastErr = &vpnv1.Error{Code: code, Message: err.Error()}
			if code == vpnv1.ErrorCode_ERROR_CODE_DNS_RESOLVE {
				lastErr = m.dnsError(ctx, err, false)
			}
			m.log.Errorf("connection failed: %v", err)
			// Без автопереподключения (или при ошибке в конфиге) повторять нечего.
			if !autoReconnect || errors.Is(err, engine.ErrConfig) {
				m.fail(sess, profileID, lastErr)
				return
			}
			attempt++
		}
		m.update(func(st *vpnv1.Status) {
			st.State = vpnv1.State_STATE_RECONNECTING
			st.ConnectedSince = nil
			st.ReconnectAttempt = uint32(attempt)
			if lastErr != nil {
				st.LastError = lastErr
			}
		})
		if attempt > 0 {
			delay := backoff(attempt, m.timings.BackoffMin, m.timings.BackoffMax)
			m.log.Infof("reconnect attempt %d in %s", attempt, delay)
			select {
			case <-ctx.Done():
				return
			case <-sess.wake:
			case <-time.After(delay):
			}
		}
	}
}

// watch проверяет туннель, пока он жив. Возвращает ошибку последней проверки
// либо woke=true, если система вышла из сна.
func (m *Manager) watch(ctx context.Context, sess *session, instance engine.Instance, checkURL string) (error, bool) {
	ticker := time.NewTicker(m.timings.CheckInterval)
	defer ticker.Stop()
	failures := 0
	for {
		select {
		case <-ctx.Done():
			return nil, false
		case <-sess.wake:
			return nil, true
		case <-ticker.C:
			err := instance.HealthCheck(m.timings.CheckTimeout, checkURL)
			if err == nil {
				failures = 0
				continue
			}
			failures++
			m.log.Warnf("health check failed (%d/%d): %v", failures, m.timings.FailThreshold, err)
			if failures >= m.timings.FailThreshold {
				return err, false
			}
		}
	}
}

// fail завершает сессию с ошибкой: туннель не поднят, kill switch снят.
func (m *Manager) fail(sess *session, profileID string, lastErr *vpnv1.Error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.session != sess {
		return // сессию уже заменили или остановили
	}
	m.session = nil
	if err := m.setFirewallLocked(false, configbuilder.Coexistence{}); err != nil {
		m.log.Errorf("disable kill switch: %v", err)
	}
	m.setLocked(&vpnv1.Status{State: vpnv1.State_STATE_DISCONNECTED, ProfileId: profileID, LastError: lastErr})
}

// Shutdown вызывается при остановке демона.
func (m *Manager) Shutdown() {
	m.Disconnect()
}

func (m *Manager) stopSessionLocked() {
	sess := m.session
	if sess == nil {
		return
	}
	m.session = nil
	sess.cancel()
	// run может ждать m.mu в update/fail, поэтому ждём завершения без блокировки.
	m.mu.Unlock()
	<-sess.done
	m.mu.Lock()
}

func (m *Manager) setFirewallLocked(killSwitch bool, coexistence configbuilder.Coexistence) error {
	active := killSwitch || len(coexistence.Links) > 0
	if !active {
		coexistence = configbuilder.Coexistence{}
	}
	if active == m.firewallActive && killSwitch == m.ksActive && reflect.DeepEqual(coexistence, m.firewallRules) {
		return nil
	}
	var err error
	if active {
		err = m.ks.Enable(killSwitch, coexistence)
	} else {
		err = m.ks.Disable()
	}
	if err == nil {
		if killSwitch {
			m.log.Infof("kill switch enabled")
		} else if m.ksActive {
			m.log.Infof("kill switch disabled")
		}
		m.ksActive = killSwitch
		m.firewallActive = active
		m.firewallRules = coexistence
	}
	return err
}

func (m *Manager) update(f func(*vpnv1.Status)) {
	m.mu.Lock()
	defer m.mu.Unlock()
	st := proto.Clone(m.status).(*vpnv1.Status)
	f(st)
	m.setLocked(st)
}

func (m *Manager) setLocked(st *vpnv1.Status) {
	st.KillSwitchActive = m.ksActive
	m.status = st
	for ch := range m.subs {
		select {
		case <-ch: // выбрасываем устаревший статус
		default:
		}
		ch <- proto.Clone(st).(*vpnv1.Status)
	}
}

func backoff(attempt int, min, max time.Duration) time.Duration {
	d := min
	for i := 1; i < attempt && d < max; i++ {
		d *= 2
	}
	if d > max {
		d = max
	}
	return d
}

// Classify сопоставляет ошибку движка коду для GUI. Тексты ошибок sing-box
// не стабильны, поэтому это эвристика: неизвестное — HEALTH_CHECK.
func Classify(err error) vpnv1.ErrorCode {
	if err == nil {
		return vpnv1.ErrorCode_ERROR_CODE_UNSPECIFIED
	}
	switch {
	case errors.Is(err, configbuilder.ErrInvalidProfile), errors.Is(err, engine.ErrConfig):
		return vpnv1.ErrorCode_ERROR_CODE_INVALID_PROFILE
	case errors.Is(err, engine.ErrStart):
		return vpnv1.ErrorCode_ERROR_CODE_TUN
	}
	msg := strings.ToLower(err.Error())
	contains := func(subs ...string) bool {
		for _, s := range subs {
			if strings.Contains(msg, s) {
				return true
			}
		}
		return false
	}
	switch {
	case contains("no such host", "lookup ", "dns", "domain not resolved"):
		return vpnv1.ErrorCode_ERROR_CODE_DNS_RESOLVE
	case contains("tls", "handshake", "reality", "certificate", "authentication", "auth failed", "x509"):
		return vpnv1.ErrorCode_ERROR_CODE_HANDSHAKE
	case contains("connection refused", "network is unreachable", "no route to host", "i/o timeout", "timeout: no recent network activity"):
		return vpnv1.ErrorCode_ERROR_CODE_SERVER_UNREACHABLE
	default:
		return vpnv1.ErrorCode_ERROR_CODE_HEALTH_CHECK
	}
}
