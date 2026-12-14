package ipc

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"syscall"

	"google.golang.org/grpc"
	"vpnclient/daemon/internal/auth"
	"vpnclient/daemon/internal/logbuf"
	"vpnclient/daemon/internal/manager"
)

func NewServer(m *manager.Manager, log *logbuf.Buffer, checker auth.Checker, activity *Activity) *grpc.Server {
	return NewRPCServer(m, log,
		grpc.Creds(auth.PeerCredentials{}),
		grpc.ChainUnaryInterceptor(activity.unary, auth.UnaryInterceptor(checker)),
		grpc.ChainStreamInterceptor(activity.stream, auth.StreamInterceptor(checker)),
	)
}

// ActivationListener возвращает сокет, переданный systemd (socket activation),
// или nil, если демон запущен не через vpnd.socket.
func ActivationListener() (net.Listener, error) {
	if os.Getenv("LISTEN_PID") != strconv.Itoa(os.Getpid()) {
		return nil, nil
	}
	n, err := strconv.Atoi(os.Getenv("LISTEN_FDS"))
	if err != nil || n != 1 {
		return nil, fmt.Errorf("expected exactly one socket from systemd, LISTEN_FDS=%q", os.Getenv("LISTEN_FDS"))
	}
	os.Unsetenv("LISTEN_PID")
	os.Unsetenv("LISTEN_FDS")
	os.Unsetenv("LISTEN_FDNAMES")
	const firstFD = 3
	// Дескриптор не должен утечь в дочерние процессы (nft).
	syscall.CloseOnExec(firstFD)
	f := os.NewFile(firstFD, "vpnd.sock")
	defer f.Close()
	return net.FileListener(f)
}

// Listen создаёт сокет сам — для запуска без systemd (разработка).
func Listen(path string) (net.Listener, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, err
	}
	if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	l, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(path, 0o666); err != nil {
		l.Close()
		return nil, err
	}
	return l, nil
}
