// Package ipc отдаёт API демона по gRPC через Unix-сокет.
//
// Подключиться к сокету может любой локальный процесс, а право на каждый
// вызов проверяет polkit (см. пакет auth).
package ipc

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"syscall"
	"time"

	C "github.com/sagernet/sing-box/constant"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
	"vpnclient/daemon/internal/auth"
	"vpnclient/daemon/internal/logbuf"
	"vpnclient/daemon/internal/manager"
	"vpnclient/daemon/internal/version"
)

type Server struct {
	vpnv1.UnimplementedVpnDaemonServer
	m   *manager.Manager
	log *logbuf.Buffer
}

func NewServer(m *manager.Manager, log *logbuf.Buffer, checker auth.Checker, activity *Activity) *grpc.Server {
	g := grpc.NewServer(
		grpc.Creds(auth.PeerCredentials{}),
		grpc.ChainUnaryInterceptor(activity.unary, auth.UnaryInterceptor(checker)),
		grpc.ChainStreamInterceptor(activity.stream, auth.StreamInterceptor(checker)),
	)
	vpnv1.RegisterVpnDaemonServer(g, &Server{m: m, log: log})
	return g
}

// Activity считает вызовы, чтобы демон мог завершиться при простое.
// Открытый поток WatchStatus (GUI запущен) — тоже активность.
type Activity struct {
	mu     sync.Mutex
	active int
	last   time.Time
}

func NewActivity() *Activity { return &Activity{last: time.Now()} }

func (a *Activity) begin() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.active++
}

func (a *Activity) end() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.active--
	a.last = time.Now()
}

// IdleFor возвращает, сколько нет ни одного вызова (0, если вызовы идут).
func (a *Activity) IdleFor() time.Duration {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.active > 0 {
		return 0
	}
	return time.Since(a.last)
}

func (a *Activity) unary(ctx context.Context, req any, _ *grpc.UnaryServerInfo, h grpc.UnaryHandler) (any, error) {
	a.begin()
	defer a.end()
	return h(ctx, req)
}

func (a *Activity) stream(srv any, ss grpc.ServerStream, _ *grpc.StreamServerInfo, h grpc.StreamHandler) error {
	a.begin()
	defer a.end()
	return h(srv, ss)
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

func (s *Server) Connect(_ context.Context, req *vpnv1.ConnectRequest) (*vpnv1.ConnectResponse, error) {
	if err := s.m.Connect(req.Profile, req.Settings); err != nil {
		if errors.Is(err, manager.ErrInvalidProfile) {
			return nil, status.Error(codes.InvalidArgument, err.Error())
		}
		return nil, status.Error(codes.Internal, err.Error())
	}
	return &vpnv1.ConnectResponse{}, nil
}

func (s *Server) Disconnect(context.Context, *vpnv1.DisconnectRequest) (*vpnv1.DisconnectResponse, error) {
	s.m.Disconnect()
	return &vpnv1.DisconnectResponse{}, nil
}

func (s *Server) GetStatus(context.Context, *vpnv1.GetStatusRequest) (*vpnv1.Status, error) {
	return s.m.Status(), nil
}

func (s *Server) WatchStatus(_ *vpnv1.WatchStatusRequest, stream grpc.ServerStreamingServer[vpnv1.Status]) error {
	ch, cancel := s.m.Subscribe()
	defer cancel()
	for {
		select {
		case <-stream.Context().Done():
			return nil
		case st, ok := <-ch:
			if !ok {
				return nil
			}
			if err := stream.Send(st); err != nil {
				return err
			}
		}
	}
}

func (s *Server) WatchLogs(req *vpnv1.WatchLogsRequest, stream grpc.ServerStreamingServer[vpnv1.LogEntry]) error {
	snapshot, ch, cancel := s.log.Subscribe()
	defer cancel()
	minLevel := logbuf.Level(req.MinLevel)
	send := func(e logbuf.Entry) error {
		if e.Level < minLevel {
			return nil
		}
		return stream.Send(&vpnv1.LogEntry{
			Time:    timestamppb.New(e.Time),
			Level:   vpnv1.LogLevel(e.Level),
			Message: e.Message,
		})
	}
	for _, e := range snapshot {
		if err := send(e); err != nil {
			return err
		}
	}
	for {
		select {
		case <-stream.Context().Done():
			return nil
		case e, ok := <-ch:
			if !ok {
				return nil
			}
			if err := send(e); err != nil {
				return err
			}
		}
	}
}

func (s *Server) GetVersion(context.Context, *vpnv1.GetVersionRequest) (*vpnv1.Version, error) {
	return &vpnv1.Version{Daemon: version.Daemon, SingBox: C.Version, Api: version.API}, nil
}
