package configbuilder

import (
	"context"
	"encoding/json"
	"slices"
	"testing"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/route/rule"
	M "github.com/sagernet/sing/common/metadata"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

func TestGeoRoutingWithManualDomains(t *testing.T) {
	settings := &vpnv1.ConnectionSettings{
		RoutingMode:    vpnv1.RoutingMode_ROUTING_MODE_BYPASS_GEO,
		BypassDomains:  []string{"*.office.example"},
		BypassRuleSets: []string{"geoip-ru", "geosite-ru", "geoip-cn", "geosite-cn", "geoip-cn"},
	}
	data, err := Build(vlessProfile(&vpnv1.Vless{Uuid: testUUID}), settings)
	if err != nil {
		t.Fatal(err)
	}
	checkWithSingBox(t, data)
	type routingRule struct {
		Domains  []string `json:"domain_suffix"`
		RuleSets []string `json:"rule_set"`
		Outbound string
		Server   string
	}
	var config struct {
		Route struct {
			RuleSets []option.RuleSet `json:"rule_set"`
			Rules    []routingRule
			Final    string
		}
		DNS struct {
			Rules []routingRule
			Final string
		}
	}
	if err := json.Unmarshal(data, &config); err != nil {
		t.Fatal(err)
	}
	if len(config.Route.RuleSets) != 4 || config.Route.Final != ProxyTag || config.DNS.Final != DNSRemoteTag {
		t.Fatal("expected four rule sets with VPN fallback")
	}
	manual, sites, ip := config.Route.Rules[3], config.Route.Rules[4], config.Route.Rules[5]
	if !slices.Equal(manual.Domains, []string{"office.example"}) ||
		!slices.Equal(sites.RuleSets, []string{"geosite-ru", "geosite-cn"}) ||
		!slices.Equal(ip.RuleSets, []string{"geoip-ru", "geoip-cn"}) ||
		manual.Outbound != DirectTag || sites.Outbound != DirectTag || ip.Outbound != DirectTag {
		t.Fatalf("unexpected bypass rules: %+v", config.Route.Rules)
	}
	if len(config.DNS.Rules) != 2 || !slices.Equal(config.DNS.Rules[0].Domains, manual.Domains) ||
		!slices.Equal(config.DNS.Rules[1].RuleSets, sites.RuleSets) ||
		config.DNS.Rules[0].Server != DNSDirectTag || config.DNS.Rules[1].Server != DNSDirectTag {
		t.Fatalf("unexpected DNS rules: %+v", config.DNS.Rules)
	}
	examples := map[string]string{
		"geoip-ru": "77.88.8.8", "geosite-ru": "yandex.ru",
		"geoip-cn": "223.5.5.5", "geosite-cn": "baidu.com",
	}
	for _, set := range config.Route.RuleSets {
		tag := set.Tag[0]
		positive := examples[tag]
		for _, address := range []string{positive, "8.8.8.8", "example.net"} {
			matched := false
			for _, entry := range set.InlineOptions.Rules {
				matcher, err := rule.NewHeadlessRule(context.Background(), entry)
				if err != nil {
					t.Fatal(err)
				}
				if matcher.Match(&adapter.InboundContext{Destination: M.ParseSocksaddrHostPort(address, 443)}) {
					matched = true
					break
				}
			}
			if matched != (address == positive) {
				t.Errorf("%s matched %s = %t", tag, address, matched)
			}
		}
	}
}

func TestGeoRoutingRejectsUnknownSet(t *testing.T) {
	_, err := Build(vlessProfile(&vpnv1.Vless{Uuid: testUUID}), &vpnv1.ConnectionSettings{
		RoutingMode: vpnv1.RoutingMode_ROUTING_MODE_BYPASS_GEO, BypassRuleSets: []string{"unknown"},
	})
	if err == nil {
		t.Fatal("expected error for unknown rule set")
	}
}
