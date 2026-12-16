// Package ipc serves the shared VPN control API.
package ipc

import (
	"context"
	"errors"
	"sync"
	"time"

	C "github.com/sagernet/sing-box/constant"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
	"vpnclient/daemon/internal/logbuf"
	"vpnclient/daemon/internal/manager"
	"vpnclient/daemon/internal/version"
)

type Server struct {
	vpnv1.UnimplementedVpnDaemonServer
	m   *manager.Manager
	log *logbuf.Buffer
}

// NewRPCServer registers the shared API with platform-specific access controls.
func NewRPCServer(m *manager.Manager, log *logbuf.Buffer, options ...grpc.ServerOption) *grpc.Server {
	g := grpc.NewServer(options...)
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

func (s *Server) Connect(ctx context.Context, req *vpnv1.ConnectRequest) (*vpnv1.ConnectResponse, error) {
	if err := s.m.Connect(ctx, req.Profile, req.Settings); err != nil {
		if errors.Is(err, manager.ErrInvalidProfile) {
			return nil, status.Error(codes.InvalidArgument, err.Error())
		}
		if ctx.Err() != nil {
			return nil, status.FromContextError(ctx.Err()).Err()
		}
		return nil, status.Error(codes.Internal, err.Error())
	}
	return &vpnv1.ConnectResponse{}, nil
}

func (s *Server) Disconnect(context.Context, *vpnv1.DisconnectRequest) (*vpnv1.DisconnectResponse, error) {
	if err := s.m.Disconnect(); err != nil {
		return nil, status.Errorf(codes.Internal, "disconnect: %v", err)
	}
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
		if e.Reset {
			if !req.GetIncludeResetMarkers() {
				return nil
			}
			return stream.Send(&vpnv1.LogEntry{ResetMarker: true})
		}
		if e.Level < minLevel {
			return nil
		}
		return stream.Send(&vpnv1.LogEntry{
			Time:    timestamppb.New(e.Time),
			Level:   vpnv1.LogLevel(e.Level),
			Message: e.Message,
		})
	}
	if err := send(logbuf.Entry{Reset: true}); err != nil {
		return err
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

func (s *Server) ClearLogs(context.Context, *vpnv1.ClearLogsRequest) (*vpnv1.ClearLogsResponse, error) {
	s.log.Clear()
	return &vpnv1.ClearLogsResponse{}, nil
}

func (s *Server) GetVersion(context.Context, *vpnv1.GetVersionRequest) (*vpnv1.Version, error) {
	return &vpnv1.Version{Daemon: version.Daemon, SingBox: C.Version, Api: version.API}, nil
}
