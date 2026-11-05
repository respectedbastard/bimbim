// vpnctl — консольный клиент демона для отладки и ручных проверок.
//
//	vpnctl status
//	vpnctl watch
//	vpnctl logs
//	vpnctl connect -profile profile.json [-killswitch] [-reconnect] [-ipv6] [-dns URL] [-bypass a.ru,b.ru]
//	vpnctl disconnect
//
// profile.json — vpn.v1.Profile в формате protojson.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"strings"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/protobuf/encoding/protojson"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

func main() {
	socket := flag.String("socket", "/run/vpnd/vpnd.sock", "path to the control socket")
	flag.Usage = func() {
		fmt.Fprintln(os.Stderr, "usage: vpnctl [-socket path] status|watch|logs|connect|disconnect|version [flags]")
	}
	flag.Parse()
	if flag.NArg() == 0 {
		flag.Usage()
		os.Exit(2)
	}
	conn, err := grpc.NewClient("unix://"+*socket, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		fatal(err)
	}
	defer conn.Close()
	c := vpnv1.NewVpnDaemonClient(conn)
	ctx := context.Background()

	switch cmd, args := flag.Arg(0), flag.Args()[1:]; cmd {
	case "status":
		st, err := c.GetStatus(ctx, &vpnv1.GetStatusRequest{})
		check(err)
		printStatus(st)
	case "watch":
		stream, err := c.WatchStatus(ctx, &vpnv1.WatchStatusRequest{})
		check(err)
		for {
			st, err := stream.Recv()
			check(err)
			printStatus(st)
		}
	case "logs":
		stream, err := c.WatchLogs(ctx, &vpnv1.WatchLogsRequest{})
		check(err)
		for {
			e, err := stream.Recv()
			check(err)
			fmt.Printf("%s %-5s %s\n", e.Time.AsTime().Local().Format(time.TimeOnly), strings.TrimPrefix(e.Level.String(), "LOG_LEVEL_"), e.Message)
		}
	case "connect":
		connect(ctx, c, args)
	case "disconnect":
		_, err := c.Disconnect(ctx, &vpnv1.DisconnectRequest{})
		check(err)
	case "version":
		v, err := c.GetVersion(ctx, &vpnv1.GetVersionRequest{})
		check(err)
		fmt.Printf("vpnd %s, sing-box %s, api %d\n", v.Daemon, v.SingBox, v.Api)
	default:
		flag.Usage()
		os.Exit(2)
	}
}

func connect(ctx context.Context, c vpnv1.VpnDaemonClient, args []string) {
	fs := flag.NewFlagSet("connect", flag.ExitOnError)
	profilePath := fs.String("profile", "", "path to profile JSON")
	killSwitch := fs.Bool("killswitch", false, "block traffic outside the tunnel")
	reconnect := fs.Bool("reconnect", true, "reconnect automatically")
	ipv6 := fs.Bool("ipv6", false, "enable IPv6 in the tunnel")
	dns := fs.String("dns", "", "DNS server, e.g. https://1.1.1.1/dns-query")
	bypass := fs.String("bypass", "", "comma-separated domains that bypass the VPN")
	fs.Parse(args)
	if *profilePath == "" {
		fatal(fmt.Errorf("-profile is required"))
	}
	data, err := os.ReadFile(*profilePath)
	check(err)
	profile := &vpnv1.Profile{}
	check(protojson.Unmarshal(data, profile))

	settings := &vpnv1.ConnectionSettings{
		RoutingMode:   vpnv1.RoutingMode_ROUTING_MODE_FULL,
		DnsServer:     *dns,
		KillSwitch:    *killSwitch,
		AutoReconnect: *reconnect,
		Ipv6:          *ipv6,
	}
	if *bypass != "" {
		settings.RoutingMode = vpnv1.RoutingMode_ROUTING_MODE_BYPASS_LIST
		settings.BypassDomains = strings.Split(*bypass, ",")
	}
	_, err = c.Connect(ctx, &vpnv1.ConnectRequest{Profile: profile, Settings: settings})
	check(err)
}

func printStatus(st *vpnv1.Status) {
	line := strings.TrimPrefix(st.State.String(), "STATE_")
	if st.ProfileId != "" {
		line += " profile=" + st.ProfileId
	}
	if st.ConnectedSince != nil {
		line += " for " + time.Since(st.ConnectedSince.AsTime()).Round(time.Second).String()
	}
	if st.KillSwitchActive {
		line += " killswitch=on"
	}
	if st.ReconnectAttempt > 0 {
		line += fmt.Sprintf(" attempt=%d", st.ReconnectAttempt)
	}
	if st.LastError != nil {
		line += fmt.Sprintf(" error=%s (%s)", strings.TrimPrefix(st.LastError.Code.String(), "ERROR_CODE_"), st.LastError.Message)
	}
	fmt.Println(line)
}

func check(err error) {
	if err != nil {
		fatal(err)
	}
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "vpnctl:", err)
	os.Exit(1)
}
