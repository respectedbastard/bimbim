// Package wincontrol provides the local Windows transport for vpnd.
package wincontrol

import (
	"context"
	"errors"
	"fmt"
	"net"
	"unsafe"

	winio "github.com/tailscale/go-winio"
	"golang.org/x/sys/windows"
)

const (
	ServiceName = "VpnClient"
	PipePath    = `\\.\pipe\vpnclient-vpnd`
	// FILE_GENERIC_READ | FILE_WRITE_DATA | FILE_WRITE_ATTRIBUTES.
	// Deliberately excludes FILE_CREATE_PIPE_INSTANCE.
	clientAccess = 0x12018b
)

var (
	kernel32      = windows.NewLazySystemDLL("kernel32.dll")
	clientSession = kernel32.NewProc("GetNamedPipeClientSessionId")
	serverProcess = kernel32.NewProc("GetNamedPipeServerProcessId")
)

func Listen() (net.Listener, error) {
	return listenPipe(PipePath)
}

func listenPipe(path string) (net.Listener, error) {
	return winio.ListenPipe(path, &winio.PipeConfig{
		// Network logons are denied. Local interactive users can connect but
		// only the current console session is authorized for RPCs.
		SecurityDescriptor: "D:P(D;;GA;;;NU)(A;;GA;;;SY)(A;;GA;;;BA)(A;;0x12018b;;;IU)",
	})
}

func ClientSession(conn net.Conn) (uint32, error) {
	return pipeID(conn, clientSession)
}

func Dial(ctx context.Context, path string) (net.Conn, error) {
	conn, err := winio.DialPipeAccess(ctx, path, clientAccess)
	if err != nil {
		return nil, err
	}
	pid, err := pipeID(conn, serverProcess)
	if err == nil {
		err = checkServiceProcess(pid)
	}
	if err != nil {
		conn.Close()
		return nil, err
	}
	return conn, nil
}

func pipeID(conn net.Conn, proc *windows.LazyProc) (uint32, error) {
	pipe, ok := conn.(interface{ Fd() uintptr })
	if !ok {
		return 0, errors.New("expected a Windows named pipe")
	}
	var id uint32
	okResult, _, callErr := proc.Call(pipe.Fd(), uintptr(unsafe.Pointer(&id)))
	if okResult == 0 {
		return 0, fmt.Errorf("%s: %w", proc.Name, callErr)
	}
	return id, nil
}

func checkServiceProcess(pid uint32) error {
	scm, err := windows.OpenSCManager(nil, nil, windows.SC_MANAGER_CONNECT)
	if err != nil {
		return err
	}
	defer windows.CloseServiceHandle(scm)
	name, err := windows.UTF16PtrFromString(ServiceName)
	if err != nil {
		return err
	}
	service, err := windows.OpenService(scm, name, windows.SERVICE_QUERY_STATUS)
	if err != nil {
		return err
	}
	defer windows.CloseServiceHandle(service)

	var status windows.SERVICE_STATUS_PROCESS
	var needed uint32
	err = windows.QueryServiceStatusEx(service, windows.SC_STATUS_PROCESS_INFO,
		(*byte)(unsafe.Pointer(&status)), uint32(unsafe.Sizeof(status)), &needed)
	if err != nil {
		return err
	}
	if pid == 0 || status.ProcessId != pid || status.CurrentState != windows.SERVICE_RUNNING {
		return errors.New("pipe server is not the running VPN Client service")
	}
	return nil
}
