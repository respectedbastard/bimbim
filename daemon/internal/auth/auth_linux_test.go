package auth

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"testing"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/health"
	healthpb "google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/status"
)

type fakeChecker struct {
	err  error
	seen []Peer
}

func (f *fakeChecker) Check(_ context.Context, p Peer) error {
	f.seen = append(f.seen, p)
	return f.err
}

// startServer поднимает настоящий gRPC-сервер на Unix-сокете с проверкой прав.
func startServer(t *testing.T, c Checker) healthpb.HealthClient {
	t.Helper()
	path := filepath.Join(t.TempDir(), "s.sock")
	l, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	s := grpc.NewServer(
		grpc.Creds(PeerCredentials{}),
		grpc.UnaryInterceptor(UnaryInterceptor(c)),
		grpc.StreamInterceptor(StreamInterceptor(c)),
	)
	healthpb.RegisterHealthServer(s, health.NewServer())
	go s.Serve(l)
	t.Cleanup(s.Stop)
	conn, err := grpc.NewClient("unix://"+path, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return healthpb.NewHealthClient(conn)
}

func TestPeerCredentialsReachChecker(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root bypasses the checker")
	}
	c := &fakeChecker{}
	client := startServer(t, c)
	if _, err := client.Check(context.Background(), &healthpb.HealthCheckRequest{}); err != nil {
		t.Fatal(err)
	}
	if len(c.seen) != 1 || c.seen[0].PID != int32(os.Getpid()) || c.seen[0].UID != uint32(os.Getuid()) {
		t.Errorf("unexpected peer: %+v (pid %d, uid %d)", c.seen, os.Getpid(), os.Getuid())
	}
}

func TestDeniedAndFailClosed(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root bypasses the checker")
	}
	for _, checkErr := range []error{ErrDenied, errors.New("polkit is not running")} {
		client := startServer(t, &fakeChecker{err: checkErr})
		_, err := client.Check(context.Background(), &healthpb.HealthCheckRequest{})
		if status.Code(err) != codes.PermissionDenied {
			t.Errorf("checker error %v: want PermissionDenied, got %v", checkErr, err)
		}
		stream, err := client.Watch(context.Background(), &healthpb.HealthCheckRequest{})
		if err == nil {
			_, err = stream.Recv()
		}
		if status.Code(err) != codes.PermissionDenied {
			t.Errorf("stream with checker error %v: want PermissionDenied, got %v", checkErr, err)
		}
	}
}

func TestProcessStartTime(t *testing.T) {
	st, err := processStartTime(int32(os.Getpid()))
	if err != nil || st == 0 {
		t.Fatalf("start time = %d, %v", st, err)
	}
	if _, err := processStartTime(-1); err == nil {
		t.Error("want error for bad pid")
	}
}
