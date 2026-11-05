package killswitch

import (
	"os"
	"os/exec"
	"strings"
	"testing"
)

var testCfg = Config{TunInterface: "vpn0", Mark: 0x5650, LAN: []string{"192.168.0.0/16", "fe80::/10"}}

func TestScript(t *testing.T) {
	s := Script(testCfg)
	for _, want := range []string{
		`oifname "vpn0" accept`,
		"meta mark 0x5650 accept",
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
}

// TestScriptSyntax проверяет синтаксис через nft --check (нужен root).
func TestScriptSyntax(t *testing.T) {
	if os.Geteuid() != 0 {
		t.Skip("nft --check requires root")
	}
	cmd := exec.Command("nft", "--check", "-f", "-")
	cmd.Stdin = strings.NewReader(Script(testCfg))
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("nft rejected script: %v\n%s", err, out)
	}
}
