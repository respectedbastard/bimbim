// vpnd — привилегированный демон VPN-клиента. Поднимает туннель sing-box
// по командам GUI, полученным через Unix-сокет.
//
// В установленной системе запускается systemd при первом обращении к
// /run/vpnd/vpnd.sock (vpnd.socket) и завершается сам после простоя.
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
	vpnv1 "vpnclient/daemon/gen/vpn/v1"

	"vpnclient/daemon/internal/auth"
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
	socket := flag.String("socket", "/run/vpnd/vpnd.sock", "control socket path (ignored under socket activation)")
	idleExit := flag.Duration("idle-exit", 0, "exit after this long without clients while disconnected (0 = never)")
	showVersion := flag.Bool("version", false, "print version and exit")
	flag.Parse()

	if *showVersion {
		fmt.Printf("vpnd %s (sing-box %s, api %d)\n", version.Daemon, C.Version, version.API)
		return
	}
	if err := run(*socket, *idleExit); err != nil {
		fmt.Fprintln(os.Stderr, "ERROR", err)
		os.Exit(1)
	}
}

func run(socket string, idleExit time.Duration) error {
	if os.Geteuid() != 0 {
		return fmt.Errorf("vpnd must run as root")
	}
	log := logbuf.New(1000)
	log.Infof("vpnd %s starting (sing-box %s)", version.Daemon, C.Version)

	const coexistencePath = "/etc/vpnclient/coexistence.json"
	coexistence, configErr := configbuilder.LoadCoexistence(coexistencePath)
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
	if configErr != nil {
		return fmt.Errorf("load %s: %w", coexistencePath, configErr)
	}

	polkit, err := auth.NewPolkit(auth.Action)
	if err != nil {
		return err
	}
	defer polkit.Close()

	m := manager.New(engine.SingBox{Log: logbuf.SingBoxWriter{Buffer: log}}, ks, log, manager.DefaultTimings, coexistence)

	listener, err := ipc.ActivationListener()
	if err != nil {
		return err
	}
	activated := listener != nil
	if !activated {
		if listener, err = ipc.Listen(socket); err != nil {
			return err
		}
	}
	activity := ipc.NewActivity()
	server := ipc.NewServer(m, log, polkit, activity)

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

	idle := make(chan struct{})
	if idleExit > 0 {
		go watchIdle(ctx, m, activity, idleExit, idle)
	}

	serveErr := make(chan error, 1)
	go func() { serveErr <- server.Serve(listener) }()
	if activated {
		log.Infof("serving socket from systemd")
	} else {
		log.Infof("listening on %s", socket)
	}

	select {
	case <-ctx.Done():
		log.Infof("shutting down")
	case <-idle:
		log.Infof("idle for %s, exiting", idleExit)
	case err = <-serveErr:
		log.Errorf("server stopped: %v", err)
	}

	// Сначала опускаем туннель и снимаем kill switch: сеть должна вернуться
	// даже если клиенты не отключатся вовремя.
	m.Shutdown()
	stopServer(server.GracefulStop, server.Stop)
	if !activated {
		// Сокетом из systemd владеет vpnd.socket, его не трогаем.
		os.Remove(socket)
	}
	return err
}

// watchIdle закрывает idle, когда VPN выключен и клиентов нет дольше timeout.
// systemd продолжает слушать сокет и запустит демон при следующем обращении.
func watchIdle(ctx context.Context, m *manager.Manager, a *ipc.Activity, timeout time.Duration, idle chan<- struct{}) {
	ticker := time.NewTicker(min(timeout/4, 30*time.Second))
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if m.Status().State == vpnv1.State_STATE_DISCONNECTED && a.IdleFor() >= timeout {
				close(idle)
				return
			}
		}
	}
}

func stopServer(graceful, force func()) {
	stopped := make(chan struct{})
	go func() {
		graceful()
		close(stopped)
	}()
	select {
	case <-stopped:
	case <-time.After(3 * time.Second):
		force()
	}
}
