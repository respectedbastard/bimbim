package netdiagnostics

import "testing"

func TestParseResolvedDNSShowsConfiguredWireGuardDNS(t *testing.T) {
	const input = `Global: 192.0.2.53
Link 3 (wlan0): 2001:db8::53
Link 8 (corporate): 10.1.0.53#internal.example
Link 9 (empty):
`
	links := parseResolvedDNS(input, map[string]bool{"corporate": true})
	if len(links) != 3 {
		t.Fatalf("DNS links = %v", links)
	}
	link := links[2]
	if link.Name != "corporate" || !link.Wireguard || len(link.Servers) != 1 || link.Servers[0] != "10.1.0.53" {
		t.Fatalf("WireGuard DNS = %v", link)
	}
}
