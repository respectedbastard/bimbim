package ipc

import (
	"context"
	"errors"
	"net"

	"golang.org/x/sys/windows"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/peer"
	"google.golang.org/grpc/status"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
	"vpnclient/daemon/internal/logbuf"
	"vpnclient/daemon/internal/manager"
	"vpnclient/daemon/internal/wincontrol"
)

type consolePeer struct{ session uint32 }

func (consolePeer) AuthType() string { return "windows-console" }

type consoleCredentials struct{}

func (consoleCredentials) ServerHandshake(conn net.Conn) (net.Conn, credentials.AuthInfo, error) {
	session, err := wincontrol.ClientSession(conn)
	if err != nil {
		return nil, nil, err
	}
	return conn, consolePeer{session: session}, nil
}

func (consoleCredentials) ClientHandshake(context.Context, string, net.Conn) (net.Conn, credentials.AuthInfo, error) {
	return nil, nil, errors.New("server-only credentials")
}

func (consoleCredentials) Info() credentials.ProtocolInfo {
	return credentials.ProtocolInfo{SecurityProtocol: "windows-console"}
}

func (c consoleCredentials) Clone() credentials.TransportCredentials { return c }

func (consoleCredentials) OverrideServerName(string) error { return nil }

func authorizeConsole(ctx context.Context) error {
	p, ok := peer.FromContext(ctx)
	if ok {
		info, ok := p.AuthInfo.(consolePeer)
		if ok && info.session != 0 && info.session == windows.WTSGetActiveConsoleSessionId() {
			return nil
		}
	}
	return status.Error(codes.PermissionDenied, "VPN control requires the active Windows console session")
}

type consoleStream struct{ grpc.ServerStream }

func (s consoleStream) SendMsg(message any) error {
	// Fast user switching can change the active console while an RPC streams.
	if err := authorizeConsole(s.Context()); err != nil {
		return err
	}
	return s.ServerStream.SendMsg(message)
}

func NewWindowsServer(m *manager.Manager, log *logbuf.Buffer) *grpc.Server {
	return NewRPCServer(m, log, grpc.Creds(consoleCredentials{}), grpc.WaitForHandlers(true),
		grpc.UnaryInterceptor(func(ctx context.Context, req any, _ *grpc.UnaryServerInfo, next grpc.UnaryHandler) (any, error) {
			if err := authorizeConsole(ctx); err != nil {
				return nil, err
			}
			if connect, ok := req.(*vpnv1.ConnectRequest); ok && connect.GetSettings().GetKillSwitch() {
				return nil, status.Error(codes.FailedPrecondition, "kill switch is not available on Windows")
			}
			return next(ctx, req)
		}),
		grpc.StreamInterceptor(func(srv any, stream grpc.ServerStream, _ *grpc.StreamServerInfo, next grpc.StreamHandler) error {
			if err := authorizeConsole(stream.Context()); err != nil {
				return err
			}
			return next(srv, consoleStream{stream})
		}),
	)
}
