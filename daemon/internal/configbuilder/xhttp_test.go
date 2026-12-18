package configbuilder

import (
	"encoding/json"
	"strings"
	"testing"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

func TestXHTTPUsesAuthenticatedSOCKSAndRestrictsDirectRoute(t *testing.T) {
	profile := vlessProfile(&vpnv1.Vless{
		Uuid: testUUID,
		Tls:  &vpnv1.Tls{ServerName: "tls.example", Alpn: []string{"h2"}},
		Transport: &vpnv1.Transport{Kind: &vpnv1.Transport_Xhttp{
			Xhttp: &vpnv1.XhttpTransport{Path: "/tunnel", Host: "front.example", Mode: "stream-up"},
		}},
	})
	config, err := Build(profile, nil)
	if err != nil {
		t.Fatal(err)
	}
	singBox, xray, err := PrepareXHTTP(config,
		SOCKSListener{Port: 21280, Password: "proxy-test"},
		SOCKSListener{Port: 21281, Password: "egress-test"},
	)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(singBox), testUUID) || strings.Contains(string(singBox), xrayConfigKey) {
		t.Fatal("sing-box configuration retained Xray credentials or metadata")
	}
	checkWithSingBox(t, singBox)

	var routing struct {
		Route struct {
			Rules []map[string]json.RawMessage
		}
	}
	if err := json.Unmarshal(singBox, &routing); err != nil {
		t.Fatal(err)
	}
	rules := routing.Route.Rules
	if len(rules) < 2 || string(rules[0]["inbound"]) != `["xray-egress"]` ||
		string(rules[0]["domain"]) != `["example.com"]` ||
		string(rules[0]["port"]) != `[443]` ||
		string(rules[1]["action"]) != `"reject"` {
		t.Fatalf("unexpected egress rules %v", rules)
	}
	for _, value := range []string{
		`"network":"xhttp"`, `"mode":"stream-up"`, `"serverName":"tls.example"`,
		`"dialerProxy":"xray-egress"`, `"pass":"proxy-test"`, `"pass":"egress-test"`,
	} {
		if !strings.Contains(string(xray), value) {
			t.Errorf("missing Xray setting %s", value)
		}
	}
}
