// Package ipc отдаёт API демона по gRPC через Unix-сокет.
//
// Доступ ограничен правами на сокет: 0660, владелец root, группа из настроек.
package ipc

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"os/user"
	"path/filepath"
	"strconv"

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

func NewServer(m *manager.Manager, log *logbuf.Buffer) *grpc.Server {
	g := grpc.NewServer()
	vpnv1.RegisterVpnDaemonServer(g, &Server{m: m, log: log})
	return g
}

// Listen создаёт сокет с правами 0660 и указанной группой.
func Listen(path, group string) (net.Listener, error) {
	grp, err := user.LookupGroup(group)
	if err != nil {
		return nil, fmt.Errorf("lookup group %q: %w", group, err)
	}
	gid, err := strconv.Atoi(grp.Gid)
	if err != nil {
		return nil, fmt.Errorf("bad gid %q", grp.Gid)
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, err
	}
	if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	// Сокет создаётся сразу с закрытыми правами, чтобы не было окна,
	// когда к нему может подключиться кто угодно.
	l, err := listenWithUmask(path, 0o177)
	if err != nil {
		return nil, err
	}
	if err := os.Chown(path, 0, gid); err != nil {
		l.Close()
		return nil, err
	}
	if err := os.Chmod(path, 0o660); err != nil {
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
