package engine

import (
	"fmt"
	"os"
	"os/exec"
	"syscall"
)

func xrayExecutable() (string, error) {
	for _, path := range []string{"/usr/lib/vpnclient/xray", "/usr/local/bin/xray", "/usr/bin/xray"} {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Mode().Perm()&0111 != 0 {
			return path, nil
		}
	}
	return "", fmt.Errorf("Xray Core is missing; reinstall the VPN Client package or install Xray Core in /usr/local/bin/xray")
}

func startXrayChild(command *exec.Cmd) (func(), error) {
	command.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
	if err := command.Start(); err != nil {
		return nil, err
	}
	return func() {}, nil
}
