package configbuilder

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/netip"
	"strings"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

const xrayConfigKey = "_vpnclient_xray"
const xrayEgressTag = "xray-egress"

type xrayOutbound struct {
	Server   string
	Port     uint32
	Outbound obj
}

func buildXrayOutbound(p *vpnv1.Profile) (*xrayOutbound, error) {
	server := strings.TrimSpace(p.Server)
	v := p.GetVless()
	xhttp := v.GetTransport().GetXhttp()
	if !validHost(server) || p.Port == 0 || p.Port > 65535 || !uuidRe.MatchString(v.Uuid) {
		return nil, invalid("invalid VLESS/XHTTP server or UUID")
	}
	if v.Flow != "" || (v.PacketEncoding != "" && v.PacketEncoding != "xudp") {
		return nil, invalid("XHTTP requires empty flow and default or xudp packet encoding")
	}
	mode := xhttp.Mode
	switch mode {
	case "":
		mode = "auto"
	case "auto", "packet-up", "stream-up", "stream-one":
	default:
		return nil, invalid("unsupported XHTTP mode")
	}
	path := xhttp.Path
	if path == "" {
		path = "/"
	}
	if !strings.HasPrefix(path, "/") || strings.ContainsAny(path, "\r\n\x00") ||
		strings.ContainsAny(xhttp.Host, "\r\n\x00") {
		return nil, invalid("invalid XHTTP path or host")
	}

	stream := obj{
		"network":       "xhttp",
		"xhttpSettings": obj{"host": xhttp.Host, "path": path, "mode": mode},
		"sockopt":       obj{"dialerProxy": xrayEgressTag},
	}
	if err := setXraySecurity(stream, server, v.Tls); err != nil {
		return nil, err
	}
	outbound := obj{
		"protocol": "vless",
		"settings": obj{"vnext": []obj{{
			"address": server,
			"port":    p.Port,
			"users":   []obj{{"id": v.Uuid, "encryption": "none"}},
		}}},
		"streamSettings": stream,
	}
	return &xrayOutbound{Server: server, Port: p.Port, Outbound: outbound}, nil
}

func setXraySecurity(stream obj, server string, tls *vpnv1.Tls) error {
	if tls == nil {
		stream["security"] = "none"
		return nil
	}
	if _, err := buildTLS(tls); err != nil {
		return err
	}
	if tls.Insecure {
		return invalid("XHTTP requires TLS certificate verification")
	}
	for _, protocol := range tls.Alpn {
		if protocol != "h2" && protocol != "http/1.1" {
			return invalid("XHTTP supports h2 and http/1.1 in this client")
		}
	}
	serverName := tls.ServerName
	if serverName == "" {
		serverName = server
	}
	if tls.Reality != nil {
		key, err := base64.RawURLEncoding.DecodeString(tls.Reality.PublicKey)
		if err != nil || len(key) != 32 || len(tls.Reality.ShortId)%2 != 0 {
			return invalid("invalid REALITY public key or short ID")
		}
		fingerprint := tls.UtlsFingerprint
		if fingerprint == "" {
			fingerprint = "chrome"
		}
		stream["security"] = "reality"
		stream["realitySettings"] = obj{
			"serverName": serverName, "fingerprint": fingerprint,
			"password": tls.Reality.PublicKey, "shortId": tls.Reality.ShortId,
		}
		return nil
	}
	settings := obj{"serverName": serverName}
	if len(tls.Alpn) != 0 {
		settings["alpn"] = tls.Alpn
	}
	if tls.UtlsFingerprint != "" {
		settings["fingerprint"] = tls.UtlsFingerprint
	}
	stream["security"] = "tls"
	stream["tlsSettings"] = settings
	return nil
}

type SOCKSListener struct {
	Port     int
	Password string
}

// PrepareXHTTP replaces the internal Xray configuration with an authenticated
// SOCKS outbound. Xray's own sockets use a second authenticated SOCKS listener
// whose route permits only the profile's endpoint through sing-box's direct
// outbound.
func PrepareXHTTP(config []byte, proxy, egress SOCKSListener) (singBox, xray []byte, err error) {
	var options map[string]json.RawMessage
	if err := json.Unmarshal(config, &options); err != nil {
		return nil, nil, err
	}
	data, enabled := options[xrayConfigKey]
	if !enabled {
		return config, nil, nil
	}
	delete(options, xrayConfigKey)
	var spec xrayOutbound
	if err := json.Unmarshal(data, &spec); err != nil {
		return nil, nil, err
	}
	const loopback = "127.0.0.1"
	const user = "vpnclient"
	var inbounds []json.RawMessage
	var outbounds []json.RawMessage
	var route map[string]json.RawMessage
	for _, field := range []struct {
		Name string
		Dest any
	}{{"inbounds", &inbounds}, {"outbounds", &outbounds}, {"route", &route}} {
		if err := json.Unmarshal(options[field.Name], field.Dest); err != nil {
			return nil, nil, err
		}
	}
	var rules []json.RawMessage
	if err := json.Unmarshal(route["rules"], &rules); err != nil {
		return nil, nil, err
	}
	if len(outbounds) == 0 || route == nil || spec.Outbound == nil {
		return nil, nil, errors.New("incomplete XHTTP configuration")
	}
	inbounds, err = appendJSON(inbounds, obj{
		"type": "socks", "tag": xrayEgressTag,
		"listen": loopback, "listen_port": egress.Port,
		"users": []obj{{"username": user, "password": egress.Password}},
	})
	if err != nil {
		return nil, nil, err
	}
	outbounds[0], err = json.Marshal(obj{
		"type": "socks", "tag": ProxyTag, "version": "5",
		"server": loopback, "server_port": proxy.Port,
		// Keep the local SOCKS connection out of physical interface auto-binding.
		"inet4_bind_address": loopback,
		"username":           user, "password": proxy.Password,
	})
	if err != nil {
		return nil, nil, err
	}
	allowed := obj{
		"inbound": []string{xrayEgressTag}, "network": "tcp",
		"port": []uint32{spec.Port}, "action": "route", "outbound": DirectTag,
	}
	if address, err := netip.ParseAddr(spec.Server); err == nil {
		allowed["ip_cidr"] = []string{netip.PrefixFrom(address, address.BitLen()).String()}
	} else {
		allowed["domain"] = []string{strings.ToLower(spec.Server)}
	}
	egressRules, err := appendJSON(nil, allowed, obj{"inbound": []string{xrayEgressTag}, "action": "reject"})
	if err != nil {
		return nil, nil, err
	}
	route["rules"], err = json.Marshal(append(egressRules, rules...))
	if err != nil {
		return nil, nil, err
	}
	for _, field := range []struct {
		Name  string
		Value any
	}{{"inbounds", inbounds}, {"outbounds", outbounds}, {"route", route}} {
		options[field.Name], err = json.Marshal(field.Value)
		if err != nil {
			return nil, nil, err
		}
	}
	singBox, err = json.Marshal(options)
	if err != nil {
		return nil, nil, err
	}
	xray, err = json.Marshal(obj{
		"log": obj{"loglevel": "warning"},
		"inbounds": []obj{{
			"listen": loopback, "port": proxy.Port, "protocol": "socks",
			"settings": obj{"auth": "password", "accounts": []obj{{"user": user, "pass": proxy.Password}}, "udp": true},
		}},
		"outbounds": []obj{spec.Outbound, {
			"tag": xrayEgressTag, "protocol": "socks",
			"settings": obj{"servers": []obj{{
				"address": loopback, "port": egress.Port,
				"users": []obj{{"user": user, "pass": egress.Password}},
			}}},
		}},
	})
	if err != nil {
		return nil, nil, err
	}
	return singBox, xray, nil
}

func HasXHTTP(config []byte) bool {
	var options struct {
		Xray json.RawMessage `json:"_vpnclient_xray"`
	}
	return json.Unmarshal(config, &options) == nil && len(options.Xray) != 0
}

func appendJSON(items []json.RawMessage, values ...obj) ([]json.RawMessage, error) {
	for _, value := range values {
		data, err := json.Marshal(value)
		if err != nil {
			return nil, err
		}
		items = append(items, data)
	}
	return items, nil
}
