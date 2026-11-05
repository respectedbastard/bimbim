// vpnd — привилегированный демон VPN-клиента. Поднимает туннель sing-box
// по командам GUI, полученным через Unix-сокет.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"

	C "github.com/sagernet/sing-box/constant"

	"vpnclient/daemon/internal/configbuilder"
	"vpnclient/daemon/internal/engine"
	"vpnclient/daemon/internal/ipc"
	"vpnclient/daemon/internal/killswitch"
	"vpnclient/daemon/internal/logbuf"
	"vpnclient/daemon/internal/manager"
	"vpnclient/daemon/internal/sysmon"
	"vpnclient/daemon/internal/version"
)

func main() {
	socket := flag.String("socket", "/run/vpnd/vpnd.sock", "path to the control socket")
	group := flag.String("group", "vpnclient", "group allowed to use the control socket")
	showVersion := flag.Bool("version", false, "print version and exit")
	flag.Parse()

	if *showVersion {
		fmt.Printf("vpnd %s (sing-box %s, api %d)\n", version.Daemon, C.Version, version.API)
		return
	}
	if err := run(*socket, *group); err != nil {
		fmt.Fprintln(os.Stderr, "ERROR", err)
		os.Exit(1)
	}
}

func run(socket, group string) error {
	if os.Geteuid() != 0 {
		return fmt.Errorf("vpnd must run as root")
	}
	log := logbuf.New(1000)
	log.Infof("vpnd %s starting (sing-box %s)", version.Daemon, C.Version)

	ks := killswitch.New(killswitch.Config{
		TunInterface: configbuilder.TunInterface,
		Mark:         configbuilder.RoutingMark,
		LAN:          configbuilder.PrivateRanges,
	})
	// После аварийного завершения таблица блокировки могла остаться.
	// Без активного подключения она не нужна, иначе пользователь останется без сети.
	if err := ks.Disable(); err != nil {
		log.Warnf("remove stale kill switch: %v", err)
	}

	m := manager.New(engine.SingBox{Log: logbuf.SingBoxWriter{Buffer: log}}, ks, log, manager.DefaultTimings)

	listener, err := ipc.Listen(socket, group)
	if err != nil {
		return err
	}
	server := ipc.NewServer(m, log)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer cancel()

	go func() {
		if err := sysmon.WatchResume(ctx, func() {
			log.Infof("system resumed")
			m.Wake()
		}); err != nil {
			log.Warnf("sleep monitor disabled: %v", err)
		}
	}()

	serveErr := make(chan error, 1)
	go func() { serveErr <- server.Serve(listener) }()
	log.Infof("listening on %s (group %s)", socket, group)

	select {
	case <-ctx.Done():
		log.Infof("shutting down")
	case err = <-serveErr:
		log.Errorf("server stopped: %v", err)
	}

	// Сначала опускаем туннель и снимаем kill switch: сеть должна вернуться
	// даже если клиенты не отключатся вовремя.
	m.Shutdown()
	stopped := make(chan struct{})
	go func() {
		server.GracefulStop()
		close(stopped)
	}()
	select {
	case <-stopped:
	case <-time.After(3 * time.Second):
		server.Stop()
	}
	os.Remove(socket)
	return err
}
