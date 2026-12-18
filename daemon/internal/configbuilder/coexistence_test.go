//go:build linux

package configbuilder

import (
	"encoding/json"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"testing"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

func TestCoexistenceConfig(t *testing.T) {
	path := filepath.Join(t.TempDir(), "coexistence.json")
	if c, err := LoadCoexistence(path); err != nil || c.Enabled() {
		t.Fatalf("missing config must leave coexistence disabled: %+v, %v", c, err)
	}
	data := `{
		"links": [
			{"interface":"wg-work","networks":["10.20.0.0/24"],"domains":["CORP.EXAMPLE."],"dns":"10.20.0.2"},
			{"interface":"tun0","domains":["vpn.corp.example"],"dns":"10.30.0.2"}
		],
		"endpoints":[{"address":"203.0.113.8","port":1194,"transport":"udp"}]
	}`
	if err := os.WriteFile(path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
	config, err := LoadCoexistence(path)
	if err != nil {
		t.Fatal(err)
	}
	input := &vpnv1.ConnectionSettings{RoutingMode: vpnv1.RoutingMode_ROUTING_MODE_BYPASS_LIST, BypassDomains: []string{"corp.example"}}
	output, err := BuildWithCoexistence(vlessProfile(&vpnv1.Vless{Uuid: testUUID}), input, config)
	if err != nil {
		t.Fatal(err)
	}
	checkWithSingBox(t, output)
	var parsed struct {
		DNS struct {
			Servers []obj
			Rules   []obj
			Final   string
		}
		Inbounds []struct {
			Excluded []string `json:"route_exclude_address"`
		}
	}
	if err := json.Unmarshal(output, &parsed); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal([]string{
		parsed.DNS.Rules[0]["server"].(string), parsed.DNS.Rules[1]["server"].(string), parsed.DNS.Rules[2]["server"].(string),
	}, []string{"dns-vpn-tun0", "dns-vpn-wg-work", DNSDirectTag}) {
		t.Fatalf("unexpected DNS rule order: %v", parsed.DNS.Rules)
	}
	if parsed.DNS.Final != DNSRemoteTag || parsed.DNS.Servers[0]["type"] != "https" ||
		parsed.DNS.Servers[2]["bind_interface"] != "wg-work" || parsed.DNS.Servers[3]["bind_interface"] != "tun0" {
		t.Fatalf("unexpected DNS configuration: %+v", parsed.DNS)
	}
	for _, route := range []string{"10.20.0.0/24", "10.30.0.2/32", "203.0.113.8/32"} {
		if !slices.Contains(parsed.Inbounds[0].Excluded, route) {
			t.Errorf("missing route exclusion %s", route)
		}
	}
}

func TestCoexistenceRejectsOverlappingNetworks(t *testing.T) {
	config := Coexistence{Links: []ExternalVPN{
		{Interface: "wg-work", Networks: []netip.Prefix{netip.MustParsePrefix("10.20.0.0/24")}},
		{Interface: "tun0", Domains: []string{"corp.example"}, DNS: netip.MustParseAddr("10.20.0.2")},
	}}
	if err := config.normalize(); err == nil {
		t.Fatal("expected the DNS address on the wrong network to be rejected")
	}
}

func TestCoexistenceFromAppOverridesDaemonDefaults(t *testing.T) {
	defaults := Coexistence{BootstrapDNS: "https://8.8.8.8/dns-query"}
	inherited, err := ResolveCoexistence(nil, defaults)
	if err != nil || inherited.BootstrapDNS != defaults.BootstrapDNS {
		t.Fatalf("expected daemon defaults, got %+v, %v", inherited, err)
	}
	disabled, err := ResolveCoexistence(&vpnv1.VPNCoexistence{}, defaults)
	if err != nil || disabled.Enabled() {
		t.Fatalf("expected explicit opt-out, got %+v, %v", disabled, err)
	}
	request := &vpnv1.VPNCoexistence{
		Enabled: true,
		Links: []*vpnv1.ExternalVPNLink{{
			InterfaceName: "tun0", Domains: []string{"office.example"}, Dns: "10.30.0.2",
		}},
		Endpoints: []string{"udp://203.0.113.8:1194"},
	}
	config, err := ResolveCoexistence(request, defaults)
	if err != nil || config.BootstrapDNS != DefaultDNS ||
		config.Links[0].Networks[0].String() != "10.30.0.2/32" ||
		config.Endpoints[0].Port != 1194 {
		t.Fatalf("unexpected app configuration: %+v, %v", config, err)
	}
	request.Endpoints = []string{"udp://office.example:1194"}
	if _, err := ResolveCoexistence(request, defaults); err == nil {
		t.Fatal("external endpoints must be numeric")
	}
}
