package configbuilder

import (
	"encoding/json"
	"errors"
	"io"
	"net/netip"
	"os"
	"regexp"
	"runtime"
	"slices"
	"strings"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

// Coexistence is an opt-in Linux configuration loaded by the daemon.
type Coexistence struct {
	BootstrapDNS string             `json:"bootstrap_dns"`
	Links        []ExternalVPN      `json:"links"`
	Endpoints    []ExternalEndpoint `json:"endpoints"`
}

type ExternalVPN struct {
	Interface string         `json:"interface"`
	Networks  []netip.Prefix `json:"networks"`
	Domains   []string       `json:"domains"`
	DNS       netip.Addr     `json:"dns"`
}

type ExternalEndpoint struct {
	Address   netip.Addr `json:"address"`
	Port      uint16     `json:"port"`
	Transport string     `json:"transport"`
}

func LoadCoexistence(path string) (Coexistence, error) {
	var config Coexistence
	file, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return config, nil
	}
	if err != nil {
		return config, err
	}
	defer file.Close()
	decoder := json.NewDecoder(file)
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&config); err != nil {
		return config, err
	}
	var extra json.RawMessage
	if err := decoder.Decode(&extra); !errors.Is(err, io.EOF) {
		return config, errors.New("expected a single coexistence configuration object")
	}
	return config, config.normalize()
}

func (c Coexistence) Enabled() bool {
	return len(c.Links) != 0 || len(c.Endpoints) != 0 || c.BootstrapDNS != ""
}

func ResolveCoexistence(request *vpnv1.VPNCoexistence, defaults Coexistence) (Coexistence, error) {
	if request == nil {
		return defaults, nil
	}
	var config Coexistence
	if !request.Enabled {
		return config, nil
	}
	if runtime.GOOS != "linux" {
		return config, invalid("VPN coexistence requires Linux")
	}
	config.BootstrapDNS = strings.TrimSpace(request.BootstrapDns)
	if config.BootstrapDNS == "" {
		config.BootstrapDNS = DefaultDNS
	}
	for _, entry := range request.Links {
		link := ExternalVPN{Interface: strings.TrimSpace(entry.GetInterfaceName()), Domains: entry.GetDomains()}
		for _, raw := range entry.GetNetworks() {
			network, err := netip.ParsePrefix(strings.TrimSpace(raw))
			if err != nil {
				return config, invalid("invalid network %q on interface %s", raw, link.Interface)
			}
			link.Networks = append(link.Networks, network)
		}
		if raw := strings.TrimSpace(entry.GetDns()); raw != "" {
			dns, err := netip.ParseAddr(raw)
			if err != nil {
				return config, invalid("invalid DNS IP %q on interface %s", raw, link.Interface)
			}
			link.DNS = dns
		}
		config.Links = append(config.Links, link)
	}
	for _, raw := range request.Endpoints {
		transport, address, _ := strings.Cut(strings.TrimSpace(raw), "://")
		endpoint, err := netip.ParseAddrPort(address)
		if err != nil {
			return config, invalid("invalid external VPN endpoint %q; enter udp://IP:port or tcp://IP:port", raw)
		}
		config.Endpoints = append(config.Endpoints, ExternalEndpoint{Address: endpoint.Addr(), Port: endpoint.Port(), Transport: strings.ToLower(transport)})
	}
	return config, config.normalize()
}

var interfaceName = regexp.MustCompile(`^[a-zA-Z0-9_.-]{1,15}$`)

func (c *Coexistence) normalize() error {
	if !c.Enabled() {
		return nil
	}
	bootstrap, err := ParseDNSServer(c.BootstrapDNS)
	if err != nil {
		return err
	}
	address, err := netip.ParseAddr(bootstrap["server"].(string))
	if err != nil || !usableAddress(address) || (bootstrap["type"] != "https" && bootstrap["type"] != "tls") {
		return invalid("bootstrap_dns must use HTTPS or TLS with an IP address")
	}

	domains := make(map[string]string)
	interfaces := make(map[string]bool)
	for i := range c.Links {
		link := &c.Links[i]
		if !interfaceName.MatchString(link.Interface) || link.Interface == "lo" || link.Interface == TunInterface || interfaces[link.Interface] {
			return invalid("invalid or duplicate external VPN interface %q", link.Interface)
		}
		interfaces[link.Interface] = true
		link.Domains, err = normalizeDomains(link.Domains)
		if err != nil {
			return err
		}
		if len(link.Domains) != 0 && !usableAddress(link.DNS) {
			return invalid("set a DNS address for %s", link.Interface)
		}
		if len(link.Domains) == 0 && link.DNS.IsValid() {
			return invalid("set DNS domains for %s", link.Interface)
		}
		for _, domain := range link.Domains {
			if other, ok := domains[domain]; ok {
				return invalid("DNS domain %s belongs to both %s and %s", domain, other, link.Interface)
			}
			domains[domain] = link.Interface
		}
		if link.DNS.IsValid() {
			link.Networks = append(link.Networks, hostPrefix(link.DNS))
		}
		if len(link.Networks) == 0 {
			return invalid("set networks or DNS for %s", link.Interface)
		}
		for j, network := range link.Networks {
			if !network.IsValid() || network.Bits() < 2 || network.Addr().Is4In6() ||
				network.Overlaps(netip.MustParsePrefix("127.0.0.0/8")) || network.Contains(netip.IPv6Loopback()) ||
				network.Overlaps(netip.MustParsePrefix(tunIPv4).Masked()) || network.Overlaps(netip.MustParsePrefix(tunIPv6).Masked()) {
				return invalid("invalid external VPN network %s", network)
			}
			network = network.Masked()
			link.Networks[j] = network
			for _, other := range c.Links[:i] {
				for _, prefix := range other.Networks {
					if network.Overlaps(prefix) {
						return invalid("external VPN networks %s and %s overlap", network, prefix)
					}
				}
			}
		}
	}
	for _, endpoint := range c.Endpoints {
		if !usableAddress(endpoint.Address) || endpoint.Port == 0 || (endpoint.Transport != "tcp" && endpoint.Transport != "udp") {
			return invalid("external VPN endpoints require an IP, port, and tcp or udp transport")
		}
	}
	return nil
}

func usableAddress(addr netip.Addr) bool {
	return addr.IsValid() && addr.Zone() == "" && !addr.Is4In6() && addr.IsGlobalUnicast()
}

func hostPrefix(addr netip.Addr) netip.Prefix {
	return netip.PrefixFrom(addr, addr.BitLen())
}

func (c Coexistence) excludedRoutes() []string {
	routes := slices.Clone(PrivateRanges)
	for _, link := range c.Links {
		for _, network := range link.Networks {
			routes = append(routes, network.String())
		}
	}
	for _, endpoint := range c.Endpoints {
		routes = append(routes, hostPrefix(endpoint.Address).String())
	}
	return routes
}

func (c Coexistence) splitDNS() (servers, rules []any) {
	type domainRule struct {
		domain string
		server string
	}
	var domains []domainRule
	for _, link := range c.Links {
		if len(link.Domains) == 0 {
			continue
		}
		tag := "dns-vpn-" + link.Interface
		servers = append(servers, obj{
			"type": "udp", "tag": tag, "server": link.DNS.String(), "bind_interface": link.Interface,
		})
		for _, domain := range link.Domains {
			domains = append(domains, domainRule{domain, tag})
		}
	}
	slices.SortStableFunc(domains, func(a, b domainRule) int {
		return len(b.domain) - len(a.domain)
	})
	for _, domain := range domains {
		rules = append(rules, obj{
			"domain_suffix": []string{domain.domain}, "action": "route", "server": domain.server,
		})
	}
	return servers, rules
}
