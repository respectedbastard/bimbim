package configbuilder

import (
	"bytes"
	"embed"
	"fmt"

	"github.com/sagernet/sing-box/common/srs"
	"github.com/sagernet/sing-box/option"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

//go:embed geodata/*.srs
var geoData embed.FS

type geoFile struct {
	file    string
	domains bool
}

var geoFiles = map[string]geoFile{
	"geoip-ru":   {"geoip-ru.srs", false},
	"geosite-ru": {"geosite-category-ru.srs", true},
	"geoip-cn":   {"geoip-cn.srs", false},
	"geosite-cn": {"geosite-geolocation-cn.srs", true},
}

type routingBypass struct {
	domains    []string
	domainTags []string
	ipTags     []string
	ruleSets   []option.RuleSet
}

func buildRoutingBypass(s *vpnv1.ConnectionSettings) (routingBypass, error) {
	var bypass routingBypass
	switch s.RoutingMode {
	case vpnv1.RoutingMode_ROUTING_MODE_UNSPECIFIED, vpnv1.RoutingMode_ROUTING_MODE_FULL:
		return bypass, nil
	case vpnv1.RoutingMode_ROUTING_MODE_BYPASS_LIST, vpnv1.RoutingMode_ROUTING_MODE_BYPASS_GEO:
		domains, err := normalizeDomains(s.BypassDomains)
		if err != nil {
			return bypass, err
		}
		bypass.domains = domains
	default:
		return bypass, invalid("unknown routing mode %d", s.RoutingMode)
	}
	if s.RoutingMode != vpnv1.RoutingMode_ROUTING_MODE_BYPASS_GEO {
		return bypass, nil
	}
	seen := make(map[string]bool)
	for _, tag := range s.BypassRuleSets {
		if seen[tag] {
			continue
		}
		seen[tag] = true
		source, ok := geoFiles[tag]
		if !ok {
			return bypass, invalid("unknown geo rule set %q", tag)
		}
		data, err := geoData.ReadFile("geodata/" + source.file)
		if err != nil {
			return bypass, fmt.Errorf("read geo rule set %s: %w", tag, err)
		}
		// Recover the serializable prefixes and domains from their binary form.
		ruleSet, err := srs.Read(bytes.NewReader(data), true)
		if err != nil {
			return bypass, fmt.Errorf("decode geo rule set %s: %w", tag, err)
		}
		bypass.ruleSets = append(bypass.ruleSets, option.RuleSet{
			Tag: []string{tag}, InlineOptions: ruleSet.Options,
		})
		if source.domains {
			bypass.domainTags = append(bypass.domainTags, tag)
		} else {
			bypass.ipTags = append(bypass.ipTags, tag)
		}
	}
	return bypass, nil
}
