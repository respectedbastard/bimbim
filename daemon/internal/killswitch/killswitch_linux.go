// Package killswitch блокирует исходящий трафик мимо туннеля через nftables.
//
// Правила пропускают только: loopback, TUN-интерфейс, трафик самого sing-box
// (помечен route.default_mark), DHCP/ND и локальные сети. Таблица существует,
// пока пользователь хочет быть в VPN: в том числе во время переподключения,
// когда TUN-интерфейса нет и иначе трафик ушёл бы напрямую.
package killswitch

import (
	"bytes"
	"fmt"
	"os/exec"
	"strings"

	"vpnclient/daemon/internal/configbuilder"
)

const table = "vpnclient_killswitch"

type Config struct {
	TunInterface string
	Mark         uint32
	// LAN — локальные сети, доступ к которым не блокируется.
	LAN         []string
	Coexistence configbuilder.Coexistence
}

type NFTables struct {
	cfg Config
	// run выполняет nft-скрипт; подменяется в тестах.
	run func(script string) error
}

func New(cfg Config) *NFTables {
	return &NFTables{cfg: cfg, run: runNFT}
}

// Enable атомарно создаёт (или пересоздаёт) таблицу блокировки.
func (k *NFTables) Enable(full bool, coexistence configbuilder.Coexistence) error {
	cfg := k.cfg
	cfg.Coexistence = coexistence
	return k.run(Script(cfg, full))
}

// Disable удаляет таблицу. Отсутствие таблицы ошибкой не считается.
func (k *NFTables) Disable() error {
	return k.run(fmt.Sprintf("table inet %s {}\ndelete table inet %s\n", table, table))
}

// Script возвращает nft-скрипт, который заменяет таблицу одной транзакцией.
func Script(cfg Config, full bool) string {
	var v4, v6 []string
	for _, cidr := range cfg.LAN {
		if strings.Contains(cidr, ":") {
			v6 = append(v6, cidr)
		} else {
			v4 = append(v4, cidr)
		}
	}
	v4 = append(v4, "224.0.0.0/4", "255.255.255.255/32")
	v6 = append(v6, "ff00::/8")

	var b strings.Builder
	// Объявление пустой таблицы перед delete делает скрипт идемпотентным.
	fmt.Fprintf(&b, "table inet %s {}\n", table)
	fmt.Fprintf(&b, "delete table inet %s\n", table)
	fmt.Fprintf(&b, "table inet %s {\n", table)
	b.WriteString("  chain output {\n")
	b.WriteString("    type filter hook output priority 0; policy accept;\n")
	b.WriteString("    oifname \"lo\" accept\n")
	for _, endpoint := range cfg.Coexistence.Endpoints {
		fmt.Fprintf(&b, "    %s daddr %s %s dport %d accept\n",
			ipFamily(endpoint.Address.Is4()), endpoint.Address, endpoint.Transport, endpoint.Port)
	}
	for _, link := range cfg.Coexistence.Links {
		// Only the engine's split-DNS queries go to the external VPN.
		fmt.Fprintf(&b, "    oifname %q meta mark != 0x%x meta l4proto { tcp, udp } th dport 53 drop\n", link.Interface, cfg.Mark)
		for _, prefix := range link.Networks {
			family := ipFamily(prefix.Addr().Is4())
			fmt.Fprintf(&b, "    oifname %q %s daddr %s accept\n", link.Interface, family, prefix)
			fmt.Fprintf(&b, "    %s daddr %s reject with icmpx admin-prohibited\n", family, prefix)
		}
	}
	if full {
		fmt.Fprintf(&b, "    oifname %q accept\n", cfg.TunInterface)
		fmt.Fprintf(&b, "    meta mark 0x%x accept\n", cfg.Mark)
		b.WriteString("    udp sport 68 udp dport 67 accept\n")
		b.WriteString("    udp sport 546 udp dport 547 accept\n")
		b.WriteString("    icmpv6 type { nd-router-solicit, nd-neighbor-solicit, nd-neighbor-advert, mld-listener-report, mld2-listener-report } accept\n")
		fmt.Fprintf(&b, "    ip daddr { %s } accept\n", strings.Join(v4, ", "))
		fmt.Fprintf(&b, "    ip6 daddr { %s } accept\n", strings.Join(v6, ", "))
		// reject вместо drop: приложения сразу получают ошибку, а не ждут таймаута.
		b.WriteString("    counter reject with icmpx admin-prohibited\n")
	}
	b.WriteString("  }\n")
	b.WriteString("}\n")
	return b.String()
}

func ipFamily(ipv4 bool) string {
	if ipv4 {
		return "ip"
	}
	return "ip6"
}

func runNFT(script string) error {
	cmd := exec.Command("nft", "-f", "-")
	cmd.Stdin = strings.NewReader(script)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("nft: %w: %s", err, strings.TrimSpace(stderr.String()))
	}
	return nil
}
