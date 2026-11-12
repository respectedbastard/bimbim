// Package auth решает, может ли процесс на другом конце Unix-сокета
// управлять VPN.
//
// Права на сокет открыты для всех (0666), а решение принимает polkit:
// по умолчанию доступ есть у пользователя активного локального сеанса,
// но не у SSH-сессий и фоновых процессов. root разрешён всегда.
package auth

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"

	"golang.org/x/sys/unix"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/peer"
	"google.golang.org/grpc/status"
)

// Action — действие polkit, описанное в org.vpnclient.policy.
const Action = "org.vpnclient.control"

// Peer — учётные данные процесса-клиента, полученные от ядра.
type Peer struct {
	PID int32
	UID uint32
}

// PeerInfo кладётся в AuthInfo соединения gRPC.
type PeerInfo struct {
	credentials.CommonAuthInfo
	Peer Peer
}

func (PeerInfo) AuthType() string { return "peercred" }

// PeerCredentials — транспорт gRPC без шифрования (сокет локальный),
// который при подключении запоминает SO_PEERCRED собеседника.
type PeerCredentials struct{}

func (PeerCredentials) ServerHandshake(conn net.Conn) (net.Conn, credentials.AuthInfo, error) {
	uc, ok := conn.(*net.UnixConn)
	if !ok {
		return nil, nil, errors.New("not a unix socket connection")
	}
	raw, err := uc.SyscallConn()
	if err != nil {
		return nil, nil, err
	}
	var cred *unix.Ucred
	var credErr error
	if err := raw.Control(func(fd uintptr) {
		cred, credErr = unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED)
	}); err != nil {
		return nil, nil, err
	}
	if credErr != nil {
		return nil, nil, fmt.Errorf("SO_PEERCRED: %w", credErr)
	}
	return conn, PeerInfo{
		CommonAuthInfo: credentials.CommonAuthInfo{SecurityLevel: credentials.NoSecurity},
		Peer:           Peer{PID: cred.Pid, UID: cred.Uid},
	}, nil
}

func (PeerCredentials) ClientHandshake(context.Context, string, net.Conn) (net.Conn, credentials.AuthInfo, error) {
	return nil, nil, errors.New("server-only credentials")
}

func (PeerCredentials) Info() credentials.ProtocolInfo {
	return credentials.ProtocolInfo{SecurityProtocol: "peercred"}
}

func (c PeerCredentials) Clone() credentials.TransportCredentials { return c }

func (PeerCredentials) OverrideServerName(string) error { return nil }

// Checker проверяет право процесса на действие.
type Checker interface {
	Check(ctx context.Context, p Peer) error
}

// ErrDenied — polkit отказал.
var ErrDenied = errors.New("not authorized")

func peerFromContext(ctx context.Context) (Peer, error) {
	pr, ok := peer.FromContext(ctx)
	if !ok {
		return Peer{}, errors.New("no peer")
	}
	info, ok := pr.AuthInfo.(PeerInfo)
	if !ok {
		return Peer{}, errors.New("no peer credentials")
	}
	return info.Peer, nil
}

func authorize(ctx context.Context, c Checker) error {
	p, err := peerFromContext(ctx)
	if err != nil {
		return status.Error(codes.Unauthenticated, err.Error())
	}
	if p.UID == 0 {
		return nil
	}
	if err := c.Check(ctx, p); err != nil {
		if errors.Is(err, ErrDenied) {
			return status.Error(codes.PermissionDenied, "not authorized by polkit")
		}
		// Ошибка самого polkit: отказываем, а не пропускаем.
		return status.Errorf(codes.PermissionDenied, "authorization check failed: %v", err)
	}
	return nil
}

func UnaryInterceptor(c Checker) grpc.UnaryServerInterceptor {
	return func(ctx context.Context, req any, _ *grpc.UnaryServerInfo, h grpc.UnaryHandler) (any, error) {
		if err := authorize(ctx, c); err != nil {
			return nil, err
		}
		return h(ctx, req)
	}
}

func StreamInterceptor(c Checker) grpc.StreamServerInterceptor {
	return func(srv any, ss grpc.ServerStream, _ *grpc.StreamServerInfo, h grpc.StreamHandler) error {
		if err := authorize(ss.Context(), c); err != nil {
			return err
		}
		return h(srv, ss)
	}
}

// processStartTime читает время старта процесса (поле 22 /proc/<pid>/stat).
// Вместе с PID оно однозначно задаёт процесс для polkit: подмена PID
// после завершения клиента не пройдёт.
func processStartTime(pid int32) (uint64, error) {
	data, err := os.ReadFile("/proc/" + strconv.Itoa(int(pid)) + "/stat")
	if err != nil {
		return 0, err
	}
	// Имя процесса в скобках может содержать пробелы, поэтому режем по последней «)».
	s := string(data)
	end := strings.LastIndexByte(s, ')')
	if end < 0 {
		return 0, errors.New("bad /proc stat format")
	}
	fields := strings.Fields(s[end+1:])
	const startTimeIndex = 22 - 3 // поля после «)» начинаются с третьего
	if len(fields) <= startTimeIndex {
		return 0, errors.New("bad /proc stat format")
	}
	return strconv.ParseUint(fields[startTimeIndex], 10, 64)
}
