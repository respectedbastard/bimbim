package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"

	C "github.com/sagernet/sing-box/constant"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/eventlog"
	"google.golang.org/grpc"

	"vpnclient/daemon/internal/configbuilder"
	"vpnclient/daemon/internal/engine"
	"vpnclient/daemon/internal/ipc"
	"vpnclient/daemon/internal/logbuf"
	"vpnclient/daemon/internal/manager"
	"vpnclient/daemon/internal/version"
	"vpnclient/daemon/internal/wincontrol"
)

func main() {
	showVersion := flag.Bool("version", false, "print version and exit")
	flag.Parse()
	if *showVersion {
		fmt.Printf("vpnd %s (sing-box %s, api %d)\n", version.Daemon, C.Version, version.API)
		return
	}
	if err := svc.Run(wincontrol.ServiceName, vpnService{}); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

// Windows preview: refuse requests for a kill switch until filtering is implemented.
type unavailableKillSwitch struct{}

func (unavailableKillSwitch) Enable(bool, configbuilder.Coexistence) error {
	return errors.New("kill switch is not available on Windows")
}
func (unavailableKillSwitch) Disable() error { return nil }

type vpnService struct{}

func (vpnService) Execute(_ []string, requests <-chan svc.ChangeRequest, updates chan<- svc.Status) (bool, uint32) {
	updates <- svc.Status{State: svc.StartPending}
	if err := serveWindows(requests, updates); err != nil {
		if log, openErr := eventlog.Open(wincontrol.ServiceName); openErr == nil {
			log.Error(1, err.Error())
			log.Close()
		}
		return false, 1
	}
	return false, 0
}

func serveWindows(requests <-chan svc.ChangeRequest, updates chan<- svc.Status) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	// The installer places the service under Program Files with its inherited
	// ACL. Keep the engine cache inside that directory, away from System32.
	cache := filepath.Join(filepath.Dir(exe), "cache.db")

	log := logbuf.New(1000)
	log.Infof("vpnd %s starting (sing-box %s)", version.Daemon, C.Version)
	m := manager.New(engine.SingBox{Log: logbuf.SingBoxWriter{Buffer: log}, CachePath: cache}, unavailableKillSwitch{}, log, manager.DefaultTimings, configbuilder.Coexistence{})
	listener, err := wincontrol.Listen()
	if err != nil {
		return err
	}
	defer listener.Close()
	server := ipc.NewWindowsServer(m, log)
	defer func() {
		server.Stop()
		m.Shutdown()
	}()

	serveErr := make(chan error, 1)
	go func() { serveErr <- server.Serve(listener) }()
	running := svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown | svc.AcceptPowerEvent}
	updates <- running

	for {
		select {
		case err := <-serveErr:
			if errors.Is(err, grpc.ErrServerStopped) || errors.Is(err, context.Canceled) {
				return nil
			}
			return err
		case request, ok := <-requests:
			if !ok {
				return nil
			}
			switch request.Cmd {
			case svc.Interrogate:
				updates <- running
			case svc.Stop, svc.Shutdown:
				updates <- svc.Status{State: svc.StopPending, WaitHint: 10000}
				return nil
			case svc.PowerEvent:
				const resumeAutomatic = 0x12 // PBT_APMRESUMEAUTOMATIC
				if request.EventType == resumeAutomatic {
					log.Infof("system resumed")
					m.Wake()
				}
			}
		}
	}
}
