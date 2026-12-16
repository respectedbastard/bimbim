package netdiagnostics

import (
	"context"
	"encoding/json"
	"net/netip"
	"os"
	"os/exec"
	"strings"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

// DNSInterfaces reports resolver configuration. A DNS server on a link is
// not proof that the resolver sent a particular query over that link.
func DNSInterfaces(ctx context.Context) []*vpnv1.DNSInterface {
	data, err := exec.CommandContext(ctx, "resolvectl", "dns").Output()
	if err == nil {
		wireguard := wireGuardLinks(ctx)
		if links := parseResolvedDNS(string(data), wireguard); len(links) > 0 {
			return links
		}
	}

	data, err = os.ReadFile("/etc/resolv.conf")
	if err != nil {
		return nil
	}
	var servers []string
	for line := range strings.SplitSeq(string(data), "\n") {
		fields := strings.Fields(line)
		if len(fields) >= 2 && fields[0] == "nameserver" {
			servers = appendDNS(servers, fields[1])
		}
	}
	if len(servers) == 0 {
		return nil
	}
	return []*vpnv1.DNSInterface{{Servers: servers}}
}

func wireGuardLinks(ctx context.Context) map[string]bool {
	data, err := exec.CommandContext(ctx, "ip", "-details", "-json", "link", "show", "up", "type", "wireguard").Output()
	if err != nil {
		return nil
	}
	var links []struct {
		Name string `json:"ifname"`
		Info struct {
			Kind string `json:"info_kind"`
		} `json:"linkinfo"`
	}
	if json.Unmarshal(data, &links) != nil {
		return nil
	}
	names := make(map[string]bool, len(links))
	for _, link := range links {
		if link.Info.Kind == "wireguard" {
			names[link.Name] = true
		}
	}
	return names
}

func parseResolvedDNS(output string, wireguard map[string]bool) []*vpnv1.DNSInterface {
	var links []*vpnv1.DNSInterface
	for line := range strings.SplitSeq(output, "\n") {
		label, addresses, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		var name string
		switch {
		case label == "Global":
		case strings.HasPrefix(label, "Link ") && strings.HasSuffix(label, ")"):
			_, name, ok = strings.Cut(strings.TrimSuffix(label, ")"), " (")
			if !ok {
				continue
			}
		default:
			continue
		}
		var servers []string
		for _, address := range strings.Fields(addresses) {
			servers = appendDNS(servers, address)
		}
		if len(servers) != 0 {
			links = append(links, &vpnv1.DNSInterface{Name: name, Servers: servers, Wireguard: wireguard[name]})
		}
	}
	return links
}

func appendDNS(servers []string, token string) []string {
	token, _, _ = strings.Cut(token, "#")
	if addr, err := netip.ParseAddr(token); err == nil {
		return append(servers, addr.WithZone("").String())
	}
	if addr, err := netip.ParseAddrPort(token); err == nil {
		return append(servers, addr.Addr().WithZone("").String())
	}
	return servers
}
