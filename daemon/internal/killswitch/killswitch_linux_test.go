package killswitch

import (
	"net/netip"
	"os"
	"os/exec"
	"strings"
	"testing"

	"vpnclient/daemon/internal/configbuilder"
)

var testCfg = Config{
	TunInterface: "vpn0", Mark: 0x5650, LAN: []string{"192.168.0.0/16", "fe80::/10"},
	Coexistence: configbuilder.Coexistence{
		Links: []configbuilder.ExternalVPN{
			{Interface: "wg-work", Networks: []netip.Prefix{netip.MustParsePrefix("192.168.5.0/24")}},
		},
		Endpoints: []configbuilder.ExternalEndpoint{
			{Address: netip.MustParseAddr("203.0.113.8"), Port: 1194, Transport: "udp"},
		},
	},
}

func TestScript(t *testing.T) {
	s := Script(testCfg, true)
	for _, want := range []string{
		`oifname "vpn0" accept`,
		"meta mark 0x5650 accept",
		`oifname "wg-work" meta mark != 0x5650 meta l4proto { tcp, udp } th dport 53 drop`,
		`oifname "wg-work" ip daddr 192.168.5.0/24 accept`,
		"ip daddr 203.0.113.8 udp dport 1194 accept",
		"ip daddr { 192.168.0.0/16, 224.0.0.0/4, 255.255.255.255/32 } accept",
		"ip6 daddr { fe80::/10, ff00::/8 } accept",
		"reject with icmpx admin-prohibited",
	} {
		if !strings.Contains(s, want) {
			t.Errorf("script lacks %q:\n%s", want, s)
		}
	}
	// Удаление старой таблицы должно идти в той же транзакции до создания новой.
	if strings.Index(s, "delete table") > strings.Index(s, "chain output") {
		t.Error("delete must precede table definition")
	}
	if strings.Index(s, "ip daddr 192.168.5.0/24 reject") > strings.Index(s, "meta mark 0x5650 accept") ||
		!strings.Contains(s, "ip daddr 192.168.5.0/24 reject") {
		t.Error("wrong-interface traffic must be rejected before general bypasses")
	}
}

func TestCoexistenceWithoutFullKillSwitch(t *testing.T) {
	s := Script(testCfg, false)
	if !strings.Contains(s, "th dport 53 drop") || !strings.Contains(s, "ip daddr 192.168.5.0/24 reject") {
		t.Fatal("configured DNS and destination restrictions must still apply")
	}
	if strings.Contains(s, "counter reject") || strings.Contains(s, "meta mark 0x5650 accept") {
		t.Fatal("coexistence alone must not apply the full kill switch")
	}
}

// TestScriptSyntax проверяет синтаксис через nft --check (нужен root).
func TestScriptSyntax(t *testing.T) {
	if os.Geteuid() != 0 {
		t.Skip("nft --check requires root")
	}
	cmd := exec.Command("nft", "--check", "-f", "-")
	cmd.Stdin = strings.NewReader(Script(testCfg, true))
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("nft rejected script: %v\n%s", err, out)
	}
}
