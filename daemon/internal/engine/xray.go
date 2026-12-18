package engine

import (
	"bytes"
	"context"
	"crypto/rand"
	"fmt"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"vpnclient/daemon/internal/configbuilder"
)

type xrayProcess struct {
	command *exec.Cmd
	done    chan struct{}
	release func()
	waitErr error
}

func reserveXraySOCKSPair() (configbuilder.SOCKSListener, configbuilder.SOCKSListener, error) {
	var proxy, egress configbuilder.SOCKSListener
	listeners := []*configbuilder.SOCKSListener{&proxy, &egress}
	for _, reserved := range listeners {
		socket, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			return proxy, egress, err
		}
		defer socket.Close()
		reserved.Port = socket.Addr().(*net.TCPAddr).Port
		reserved.Password = rand.Text()
	}
	return proxy, egress, nil
}

func startXray(ctx context.Context, executable string, config []byte, port int) (*xrayProcess, error) {
	command := exec.CommandContext(ctx, executable, "run", "-format", "json", "-c", "stdin:")
	command.Stdin = bytes.NewReader(config)
	for _, variable := range os.Environ() {
		name, _, _ := strings.Cut(variable, "=")
		switch strings.ToUpper(strings.ReplaceAll(name, ".", "_")) {
		case "XRAY_LOCATION_CONFDIR", "XRAY_LOCATION_CONFIG", "XRAY_BROWSER_DIALER":
			continue
		}
		command.Env = append(command.Env, variable)
	}
	release, err := startXrayChild(command)
	if err != nil {
		return nil, err
	}
	process := &xrayProcess{command: command, done: make(chan struct{}), release: release}
	go func() {
		process.waitErr = command.Wait()
		close(process.done)
	}()
	if err := process.waitForListener(ctx, port); err != nil {
		process.close()
		return nil, err
	}
	return process, nil
}

func (p *xrayProcess) waitForListener(ctx context.Context, port int) error {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	tick := time.NewTicker(30 * time.Millisecond)
	defer tick.Stop()
	address := net.JoinHostPort("127.0.0.1", strconv.Itoa(port))
	dialer := net.Dialer{Timeout: 100 * time.Millisecond}
	for {
		select {
		case <-ctx.Done():
			return fmt.Errorf("Xray SOCKS startup timed out: %w", ctx.Err())
		case <-p.done:
			return fmt.Errorf("Xray stopped before opening SOCKS (check version and configuration): %v", p.waitErr)
		case <-tick.C:
			conn, err := dialer.DialContext(ctx, "tcp4", address)
			if err == nil {
				conn.Close()
				return nil
			}
		}
	}
}

func (p *xrayProcess) close() {
	_ = p.command.Process.Kill()
	<-p.done
	p.release()
}
