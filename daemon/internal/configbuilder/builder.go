// Package configbuilder собирает конфиг sing-box из профиля и настроек,
// пришедших от GUI. Поля переносятся по белому списку: всё, что не описано
// в proto-контракте, в конфиг попасть не может.
package configbuilder

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"net/url"
	"regexp"
	"runtime"
	"strconv"
	"strings"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

const (
	TunInterface = "vpn0"
	tunIPv4      = "172.19.0.1/30"
	tunIPv6      = "fdfe:dcba:9876::1/126"
	// RoutingMark ставится на все исходящие сокеты sing-box. По ней kill switch
	// отличает трафик движка (к VPN-серверу и прямому DNS) от остального.
	RoutingMark = 0x5650

	ProxyTag        = "proxy"
	DirectTag       = "direct"
	DNSDirectTag    = "dns-direct"
	DNSRemoteTag    = "dns-remote"
	DefaultDNS      = "https://1.1.1.1/dns-query"
	DefaultCheckURL = "https://cp.cloudflare.com/generate_204"
)

// PrivateRanges — локальные сети, которые всегда идут мимо туннеля.
var PrivateRanges = []string{
	"10.0.0.0/8",
	"100.64.0.0/10",
	"169.254.0.0/16",
	"172.16.0.0/12",
	"192.168.0.0/16",
	"fc00::/7",
	"fe80::/10",
}

// ErrInvalidProfile оборачивает все ошибки валидации входных данных.
var ErrInvalidProfile = errors.New("invalid profile")

type obj = map[string]any

func invalid(format string, args ...any) error {
	return fmt.Errorf("%w: %s", ErrInvalidProfile, fmt.Sprintf(format, args...))
}

// Build возвращает JSON-конфиг sing-box.
func Build(p *vpnv1.Profile, s *vpnv1.ConnectionSettings) ([]byte, error) {
	return BuildWithCoexistence(p, s, Coexistence{})
}

func BuildWithCoexistence(p *vpnv1.Profile, s *vpnv1.ConnectionSettings, coexistence Coexistence) ([]byte, error) {
	if p == nil {
		return nil, invalid("profile is empty")
	}
	if s == nil {
		s = &vpnv1.ConnectionSettings{}
	}
	var proxy obj
	var xray *xrayOutbound
	var err error
	if p.GetVless().GetTransport().GetXhttp() != nil {
		xray, err = buildXrayOutbound(p)
	} else {
		proxy, err = buildOutbound(p)
	}
	if err != nil {
		return nil, err
	}
	bypass, err := buildRoutingBypass(s)
	if err != nil {
		return nil, err
	}
	dns, err := buildDNS(s, coexistence, bypass)
	if err != nil {
		return nil, err
	}

	address := []string{tunIPv4}
	if s.Ipv6 {
		address = append(address, tunIPv6)
	}
	tun := obj{
		"type":           "tun",
		"tag":            "tun-in",
		"interface_name": TunInterface,
		"address":        address,
		"mtu":            9000,
		"auto_route":     true,
		// Без strict_route трафик, который TUN не умеет принять (например, IPv6
		// при выключенном IPv6), ушёл бы мимо туннеля.
		"strict_route":          true,
		"route_exclude_address": coexistence.excludedRoutes(),
		"stack":                 "system",
	}

	config := obj{
		"log":      obj{"level": "info"},
		"dns":      dns,
		"inbounds": []any{tun},
		"outbounds": []any{
			proxy,
			obj{"type": "direct", "tag": DirectTag},
		},
		"route": buildRoute(bypass),
	}
	if xray != nil {
		config[xrayConfigKey] = xray
	}
	return json.Marshal(config)
}

func buildOutbound(p *vpnv1.Profile) (obj, error) {
	server := strings.TrimSpace(p.Server)
	if !validHost(server) {
		return nil, invalid("bad server address %q", p.Server)
	}
	if p.Port == 0 || p.Port > 65535 {
		return nil, invalid("bad server port %d", p.Port)
	}
	out := obj{
		"tag":         ProxyTag,
		"server":      server,
		"server_port": p.Port,
		// Адрес сервера резолвится напрямую, а не через сам туннель.
		"domain_resolver": DNSDirectTag,
	}
	switch proto := p.Protocol.(type) {
	case *vpnv1.Profile_Vless:
		return out, fillVless(out, proto.Vless)
	case *vpnv1.Profile_Hysteria2:
		return out, fillHysteria2(out, proto.Hysteria2)
	default:
		return nil, invalid("protocol is not set")
	}
}

var uuidRe = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

func fillVless(out obj, v *vpnv1.Vless) error {
	if v == nil || !uuidRe.MatchString(v.Uuid) {
		return invalid("bad VLESS uuid")
	}
	out["type"] = "vless"
	out["uuid"] = v.Uuid
	switch v.Flow {
	case "":
	case "xtls-rprx-vision":
		out["flow"] = v.Flow
	default:
		return invalid("unsupported VLESS flow %q", v.Flow)
	}
	switch v.PacketEncoding {
	case "":
	case "xudp", "packetaddr":
		out["packet_encoding"] = v.PacketEncoding
	default:
		return invalid("unsupported packet encoding %q", v.PacketEncoding)
	}
	if v.Tls != nil {
		tls, err := buildTLS(v.Tls)
		if err != nil {
			return err
		}
		out["tls"] = tls
	}
	if v.Transport != nil {
		transport, err := buildTransport(v.Transport)
		if err != nil {
			return err
		}
		if transport != nil {
			out["transport"] = transport
		}
	}
	return nil
}

var portRangeRe = regexp.MustCompile(`^(\d{1,5})(?:[:-](\d{1,5}))?$`)

func fillHysteria2(out obj, h *vpnv1.Hysteria2) error {
	if h == nil || h.Password == "" {
		return invalid("Hysteria2 password is empty")
	}
	out["type"] = "hysteria2"
	out["password"] = h.Password
	tls, err := buildTLS(h.Tls)
	if err != nil {
		return err
	}
	out["tls"] = tls
	if h.UpMbps > 0 {
		out["up_mbps"] = h.UpMbps
	}
	if h.DownMbps > 0 {
		out["down_mbps"] = h.DownMbps
	}
	switch h.ObfsType {
	case "":
	case "salamander":
		if h.ObfsPassword == "" {
			return invalid("salamander obfs password is empty")
		}
		out["obfs"] = obj{"type": "salamander", "password": h.ObfsPassword}
	default:
		return invalid("unsupported obfs %q", h.ObfsType)
	}
	if len(h.ServerPorts) > 0 {
		ports := make([]string, 0, len(h.ServerPorts))
		for _, r := range h.ServerPorts {
			m := portRangeRe.FindStringSubmatch(strings.TrimSpace(r))
			if m == nil || !validPort(m[1]) || (m[2] != "" && !validPort(m[2])) {
				return invalid("bad port range %q", r)
			}
			end := m[2]
			if end == "" {
				end = m[1]
			}
			ports = append(ports, m[1]+":"+end)
		}
		out["server_ports"] = ports
	}
	return nil
}

var fingerprints = map[string]bool{
	"chrome": true, "firefox": true, "edge": true, "safari": true, "360": true,
	"qq": true, "ios": true, "android": true, "random": true, "randomized": true,
}

func buildTLS(t *vpnv1.Tls) (obj, error) {
	out := obj{"enabled": true}
	if t == nil {
		return out, nil
	}
	if t.ServerName != "" {
		if !validHost(t.ServerName) {
			return nil, invalid("bad TLS server name %q", t.ServerName)
		}
		out["server_name"] = t.ServerName
	}
	if t.Insecure {
		out["insecure"] = true
	}
	if len(t.Alpn) > 0 {
		out["alpn"] = t.Alpn
	}
	fingerprint := t.UtlsFingerprint
	if fingerprint != "" && !fingerprints[fingerprint] {
		return nil, invalid("unsupported uTLS fingerprint %q", fingerprint)
	}
	if t.Reality != nil {
		if t.Reality.PublicKey == "" {
			return nil, invalid("Reality public key is empty")
		}
		if t.Reality.ShortId != "" && !isHex(t.Reality.ShortId) {
			return nil, invalid("bad Reality short id")
		}
		out["reality"] = obj{"enabled": true, "public_key": t.Reality.PublicKey, "short_id": t.Reality.ShortId}
		// Reality работает только поверх uTLS.
		if fingerprint == "" {
			fingerprint = "chrome"
		}
	}
	if fingerprint != "" {
		out["utls"] = obj{"enabled": true, "fingerprint": fingerprint}
	}
	return out, nil
}

func buildTransport(t *vpnv1.Transport) (obj, error) {
	switch k := t.Kind.(type) {
	case nil:
		return nil, nil
	case *vpnv1.Transport_Ws:
		out := obj{"type": "ws"}
		if k.Ws.Path != "" {
			out["path"] = k.Ws.Path
		}
		if k.Ws.Host != "" {
			out["headers"] = obj{"Host": k.Ws.Host}
		}
		if k.Ws.MaxEarlyData > 0 {
			out["max_early_data"] = k.Ws.MaxEarlyData
		}
		if k.Ws.EarlyDataHeaderName != "" {
			out["early_data_header_name"] = k.Ws.EarlyDataHeaderName
		}
		return out, nil
	case *vpnv1.Transport_Grpc:
		return obj{"type": "grpc", "service_name": k.Grpc.ServiceName}, nil
	case *vpnv1.Transport_HttpUpgrade:
		out := obj{"type": "httpupgrade"}
		if k.HttpUpgrade.Host != "" {
			out["host"] = k.HttpUpgrade.Host
		}
		if k.HttpUpgrade.Path != "" {
			out["path"] = k.HttpUpgrade.Path
		}
		return out, nil
	case *vpnv1.Transport_Http:
		out := obj{"type": "http"}
		if len(k.Http.Host) > 0 {
			out["host"] = k.Http.Host
		}
		if k.Http.Path != "" {
			out["path"] = k.Http.Path
		}
		return out, nil
	default:
		return nil, invalid("unsupported transport")
	}
}

func buildDNS(s *vpnv1.ConnectionSettings, coexistence Coexistence, bypass routingBypass) (obj, error) {
	remote, err := ParseDNSServer(s.DnsServer)
	if err != nil {
		return nil, err
	}
	remote["tag"] = DNSRemoteTag
	// Запросы пользователя уходят через туннель.
	remote["detour"] = ProxyTag
	if net.ParseIP(remote["server"].(string)) == nil {
		remote["domain_resolver"] = DNSDirectTag
	}

	direct := obj{"type": "local"}
	if coexistence.Enabled() {
		direct, err = ParseDNSServer(coexistence.BootstrapDNS)
		if err != nil {
			return nil, err
		}
	}
	direct["tag"] = DNSDirectTag
	servers, rules := coexistence.splitDNS()
	if len(bypass.domains) > 0 {
		rules = append(rules, obj{"domain_suffix": bypass.domains, "action": "route", "server": DNSDirectTag})
	}
	if len(bypass.domainTags) > 0 {
		rules = append(rules, obj{"rule_set": bypass.domainTags, "action": "route", "server": DNSDirectTag})
	}

	strategy := "ipv4_only"
	if s.Ipv6 {
		strategy = "prefer_ipv4"
	}
	dns := obj{
		"servers":  append([]any{direct, remote}, servers...),
		"final":    DNSRemoteTag,
		"strategy": strategy,
	}
	if rules != nil {
		dns["rules"] = rules
	}
	return dns, nil
}

// ParseDNSServer разбирает адрес DNS-сервера из настроек:
// "https://host/path", "tls://host[:port]", "tcp://host", "udp://host" или просто IP.
func ParseDNSServer(raw string) (obj, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		raw = DefaultDNS
	}
	if !strings.Contains(raw, "://") {
		raw = "udp://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return nil, invalid("bad DNS server %q", raw)
	}
	host := u.Hostname()
	if !validHost(host) {
		return nil, invalid("bad DNS server host %q", host)
	}
	out := obj{"server": host}
	switch u.Scheme {
	case "https":
		out["type"] = "https"
		if u.Path != "" && u.Path != "/dns-query" {
			out["path"] = u.Path
		}
	case "tls", "tcp", "udp":
		out["type"] = u.Scheme
		if u.Path != "" && u.Path != "/" {
			return nil, invalid("bad DNS server %q", raw)
		}
	default:
		return nil, invalid("unsupported DNS scheme %q", u.Scheme)
	}
	if port := u.Port(); port != "" {
		if !validPort(port) {
			return nil, invalid("bad DNS server port %q", port)
		}
		n, _ := strconv.Atoi(port)
		out["server_port"] = n
	}
	return out, nil
}

func buildRoute(bypass routingBypass) obj {
	rules := []any{
		obj{"action": "sniff"},
		obj{"protocol": "dns", "action": "hijack-dns"},
		obj{"ip_is_private": true, "action": "route", "outbound": DirectTag},
	}
	if len(bypass.domains) > 0 {
		rules = append(rules, obj{"domain_suffix": bypass.domains, "action": "route", "outbound": DirectTag})
	}
	if len(bypass.domainTags) > 0 {
		rules = append(rules, obj{"rule_set": bypass.domainTags, "action": "route", "outbound": DirectTag})
	}
	if len(bypass.ipTags) > 0 {
		rules = append(rules, obj{"rule_set": bypass.ipTags, "action": "route", "outbound": DirectTag})
	}
	route := obj{
		"rules":                   rules,
		"final":                   ProxyTag,
		"auto_detect_interface":   true,
		"default_domain_resolver": DNSDirectTag,
	}
	if runtime.GOOS == "linux" {
		route["default_mark"] = RoutingMark
	}
	if len(bypass.ruleSets) > 0 {
		route["rule_set"] = bypass.ruleSets
	}
	return route
}

func normalizeDomains(in []string) ([]string, error) {
	out := make([]string, 0, len(in))
	seen := make(map[string]bool, len(in))
	for _, d := range in {
		d = strings.ToLower(strings.TrimSpace(d))
		d = strings.TrimPrefix(d, "*.")
		d = strings.TrimPrefix(d, ".")
		d = strings.TrimSuffix(d, ".")
		if d == "" {
			continue
		}
		if !isDomain(d) {
			return nil, invalid("bad domain %q", d)
		}
		if !seen[d] {
			seen[d] = true
			out = append(out, d)
		}
	}
	return out, nil
}

var domainRe = regexp.MustCompile(`^([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)*[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)

func isDomain(s string) bool {
	return len(s) <= 253 && domainRe.MatchString(strings.ToLower(s))
}

func validHost(s string) bool {
	if _, err := netip.ParseAddr(s); err == nil {
		return true
	}
	return isDomain(s)
}

func validPort(s string) bool {
	n, err := strconv.Atoi(s)
	return err == nil && n > 0 && n <= 65535
}

func isHex(s string) bool {
	for _, c := range s {
		if !strings.ContainsRune("0123456789abcdefABCDEF", c) {
			return false
		}
	}
	return len(s) <= 16
}
