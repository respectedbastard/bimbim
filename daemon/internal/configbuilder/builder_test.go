package configbuilder

import (
	"context"
	"encoding/json"
	"errors"
	"runtime"
	"strings"
	"testing"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/option"
	sjson "github.com/sagernet/sing/common/json"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

const testUUID = "b831381d-6324-4d53-ad4f-8cda48b30811"

func vlessProfile(v *vpnv1.Vless) *vpnv1.Profile {
	return &vpnv1.Profile{Id: "1", Name: "test", Server: "example.com", Port: 443,
		Protocol: &vpnv1.Profile_Vless{Vless: v}}
}

func hy2Profile(h *vpnv1.Hysteria2) *vpnv1.Profile {
	return &vpnv1.Profile{Id: "2", Name: "hy2", Server: "203.0.113.5", Port: 8443,
		Protocol: &vpnv1.Profile_Hysteria2{Hysteria2: h}}
}

// checkWithSingBox убеждается, что конфиг принимает сам движок:
// парсер опций и создание экземпляра (без запуска TUN).
func checkWithSingBox(t *testing.T, data []byte) {
	t.Helper()
	ctx, cancel := context.WithCancel(include.Context(context.Background()))
	defer cancel()
	options, err := sjson.UnmarshalExtendedContext[option.Options](ctx, data)
	if err != nil {
		t.Fatalf("sing-box rejected config: %v\n%s", err, data)
	}
	instance, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		t.Fatalf("sing-box failed to create instance: %v\n%s", err, data)
	}
	instance.Close()
}

func TestBuildAcceptedBySingBox(t *testing.T) {
	full := &vpnv1.ConnectionSettings{RoutingMode: vpnv1.RoutingMode_ROUTING_MODE_FULL}
	bypass := &vpnv1.ConnectionSettings{
		RoutingMode:   vpnv1.RoutingMode_ROUTING_MODE_BYPASS_LIST,
		BypassDomains: []string{"Example.ru", "*.gosuslugi.ru", ".yandex.ru", ""},
		DnsServer:     "tls://dns.google",
		Ipv6:          true,
		KillSwitch:    true,
	}
	cases := []struct {
		name     string
		profile  *vpnv1.Profile
		settings *vpnv1.ConnectionSettings
	}{
		{"vless reality vision", vlessProfile(&vpnv1.Vless{
			Uuid: testUUID, Flow: "xtls-rprx-vision",
			Tls: &vpnv1.Tls{ServerName: "www.microsoft.com", UtlsFingerprint: "chrome",
				Reality: &vpnv1.Reality{PublicKey: "jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0", ShortId: "0123abcd"}},
		}), full},
		{"vless tls ws", vlessProfile(&vpnv1.Vless{
			Uuid: testUUID, Tls: &vpnv1.Tls{ServerName: "cdn.example.com", Alpn: []string{"http/1.1"}},
			Transport: &vpnv1.Transport{Kind: &vpnv1.Transport_Ws{Ws: &vpnv1.WsTransport{
				Path: "/ws", Host: "cdn.example.com", MaxEarlyData: 2048, EarlyDataHeaderName: "Sec-WebSocket-Protocol"}}},
		}), bypass},
		{"vless grpc", vlessProfile(&vpnv1.Vless{
			Uuid: testUUID, Tls: &vpnv1.Tls{},
			Transport: &vpnv1.Transport{Kind: &vpnv1.Transport_Grpc{Grpc: &vpnv1.GrpcTransport{ServiceName: "svc"}}},
		}), nil},
		{"vless httpupgrade no tls", vlessProfile(&vpnv1.Vless{
			Uuid: testUUID, PacketEncoding: "xudp",
			Transport: &vpnv1.Transport{Kind: &vpnv1.Transport_HttpUpgrade{HttpUpgrade: &vpnv1.HttpUpgradeTransport{Path: "/up"}}},
		}), full},
		{"vless h2", vlessProfile(&vpnv1.Vless{
			Uuid: testUUID, Tls: &vpnv1.Tls{Alpn: []string{"h2"}},
			Transport: &vpnv1.Transport{Kind: &vpnv1.Transport_Http{Http: &vpnv1.HttpTransport{Host: []string{"a.example.com"}, Path: "/h2"}}},
		}), full},
		{"hysteria2 obfs hopping", hy2Profile(&vpnv1.Hysteria2{
			Password: "secret", Tls: &vpnv1.Tls{ServerName: "hy.example.com", Insecure: true, Alpn: []string{"h3"}},
			UpMbps: 50, DownMbps: 200, ObfsType: "salamander", ObfsPassword: "obfs",
			ServerPorts: []string{"20000-30000", "443"},
		}), bypass},
		{"hysteria2 minimal", hy2Profile(&vpnv1.Hysteria2{Password: "secret"}), full},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			data, err := Build(tc.profile, tc.settings)
			if err != nil {
				t.Fatal(err)
			}
			checkWithSingBox(t, data)
		})
	}
}

func TestBuildBypassRules(t *testing.T) {
	data, err := Build(vlessProfile(&vpnv1.Vless{Uuid: testUUID}), &vpnv1.ConnectionSettings{
		RoutingMode:   vpnv1.RoutingMode_ROUTING_MODE_BYPASS_LIST,
		BypassDomains: []string{"Example.ru", "*.example.ru", "vk.com."},
	})
	if err != nil {
		t.Fatal(err)
	}
	var cfg struct {
		DNS struct {
			Rules []struct {
				DomainSuffix []string `json:"domain_suffix"`
				Server       string   `json:"server"`
			} `json:"rules"`
			Strategy string `json:"strategy"`
		} `json:"dns"`
		Route struct {
			Rules []map[string]any `json:"rules"`
			Final string           `json:"final"`
		} `json:"route"`
	}
	if err := json.Unmarshal(data, &cfg); err != nil {
		t.Fatal(err)
	}
	if len(cfg.DNS.Rules) != 1 || strings.Join(cfg.DNS.Rules[0].DomainSuffix, ",") != "example.ru,vk.com" ||
		cfg.DNS.Rules[0].Server != DNSDirectTag {
		t.Errorf("unexpected DNS rules: %+v", cfg.DNS.Rules)
	}
	if cfg.DNS.Strategy != "ipv4_only" {
		t.Errorf("IPv6 disabled must give ipv4_only, got %q", cfg.DNS.Strategy)
	}
	last := cfg.Route.Rules[len(cfg.Route.Rules)-1]
	if last["outbound"] != DirectTag || cfg.Route.Final != ProxyTag {
		t.Errorf("unexpected route: %+v final=%s", last, cfg.Route.Final)
	}
}

func TestBuildFullModeIgnoresBypassList(t *testing.T) {
	data, err := Build(vlessProfile(&vpnv1.Vless{Uuid: testUUID}), &vpnv1.ConnectionSettings{
		RoutingMode: vpnv1.RoutingMode_ROUTING_MODE_FULL, BypassDomains: []string{"example.ru"}, BypassRuleSets: []string{"geoip-ru"},
	})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(data), "example.ru") {
		t.Errorf("full mode must not contain bypass domains: %s", data)
	}
	if strings.Contains(string(data), "geoip-ru") {
		t.Error("full mode must ignore saved geo rule sets")
	}
	if got := strings.Contains(string(data), `"default_mark":`); got != (runtime.GOOS == "linux") {
		t.Errorf("default_mark present = %t on %s", got, runtime.GOOS)
	}
}

func TestBuildRejectsInvalid(t *testing.T) {
	cases := []struct {
		name     string
		profile  *vpnv1.Profile
		settings *vpnv1.ConnectionSettings
	}{
		{"nil profile", nil, nil},
		{"no protocol", &vpnv1.Profile{Server: "example.com", Port: 443}, nil},
		{"bad uuid", vlessProfile(&vpnv1.Vless{Uuid: "nope"}), nil},
		{"bad server", &vpnv1.Profile{Server: "exa mple.com", Port: 443,
			Protocol: &vpnv1.Profile_Vless{Vless: &vpnv1.Vless{Uuid: testUUID}}}, nil},
		{"zero port", &vpnv1.Profile{Server: "example.com",
			Protocol: &vpnv1.Profile_Vless{Vless: &vpnv1.Vless{Uuid: testUUID}}}, nil},
		{"bad flow", vlessProfile(&vpnv1.Vless{Uuid: testUUID, Flow: "xtls-rprx-direct"}), nil},
		{"reality without key", vlessProfile(&vpnv1.Vless{Uuid: testUUID,
			Tls: &vpnv1.Tls{Reality: &vpnv1.Reality{}}}), nil},
		{"bad fingerprint", vlessProfile(&vpnv1.Vless{Uuid: testUUID,
			Tls: &vpnv1.Tls{UtlsFingerprint: "netscape"}}), nil},
		{"hy2 no password", hy2Profile(&vpnv1.Hysteria2{}), nil},
		{"hy2 bad obfs", hy2Profile(&vpnv1.Hysteria2{Password: "x", ObfsType: "gecko"}), nil},
		{"hy2 bad ports", hy2Profile(&vpnv1.Hysteria2{Password: "x", ServerPorts: []string{"1-99999"}}), nil},
		{"bad dns", vlessProfile(&vpnv1.Vless{Uuid: testUUID}),
			&vpnv1.ConnectionSettings{DnsServer: "file:///etc/passwd"}},
		{"bad bypass domain", vlessProfile(&vpnv1.Vless{Uuid: testUUID}),
			&vpnv1.ConnectionSettings{RoutingMode: vpnv1.RoutingMode_ROUTING_MODE_BYPASS_LIST,
				BypassDomains: []string{"evil\"domain"}}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := Build(tc.profile, tc.settings)
			if !errors.Is(err, ErrInvalidProfile) {
				t.Fatalf("want ErrInvalidProfile, got %v", err)
			}
		})
	}
}

func TestParseDNSServer(t *testing.T) {
	cases := map[string]string{
		"":                               `{"server":"1.1.1.1","type":"https"}`,
		"9.9.9.9":                        `{"server":"9.9.9.9","type":"udp"}`,
		"tls://dns.google:853":           `{"server":"dns.google","server_port":853,"type":"tls"}`,
		"https://dns.adguard.com/custom": `{"path":"/custom","server":"dns.adguard.com","type":"https"}`,
		"tcp://[2606:4700:4700::1111]":   `{"server":"2606:4700:4700::1111","type":"tcp"}`,
	}
	for in, want := range cases {
		got, err := ParseDNSServer(in)
		if err != nil {
			t.Errorf("%q: %v", in, err)
			continue
		}
		data, _ := json.Marshal(got)
		if string(data) != want {
			t.Errorf("%q: got %s, want %s", in, data, want)
		}
	}
}
