package wincontrol

import (
	"context"
	"fmt"
	"io"
	"os"
	"testing"
	"time"

	winio "github.com/tailscale/go-winio"
	"golang.org/x/sys/windows"
)

func TestPipePeerIdentityAndTransport(t *testing.T) {
	path := fmt.Sprintf(`\\.\pipe\vpnclient-test-%d`, os.Getpid())
	listener, err := listenPipe(path)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()

	pid := uint32(os.Getpid())
	var session uint32
	if err := windows.ProcessIdToSessionId(pid, &session); err != nil {
		t.Fatal(err)
	}

	serverResult := make(chan error, 1)
	go func() {
		peer, err := listener.Accept()
		if err != nil {
			serverResult <- err
			return
		}
		defer peer.Close()
		peer.SetDeadline(time.Now().Add(5 * time.Second))
		peerSession, err := ClientSession(peer)
		if err == nil && peerSession != session {
			err = fmt.Errorf("client session %d, want %d", peerSession, session)
		}
		if err == nil {
			_, err = io.CopyN(peer, peer, 4)
		}
		serverResult <- err
	}()

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	client, err := winio.DialPipeAccess(ctx, path, clientAccess)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	client.SetDeadline(time.Now().Add(5 * time.Second))

	serverPID, err := pipeID(client, serverProcess)
	if err != nil || serverPID != pid {
		t.Fatalf("server PID %d, want %d (error %v)", serverPID, pid, err)
	}
	if _, err := io.WriteString(client, "ping"); err != nil {
		t.Fatal(err)
	}
	reply := make([]byte, 4)
	if _, err := io.ReadFull(client, reply); err != nil || string(reply) != "ping" {
		t.Fatalf("reply %q, want ping (error %v)", reply, err)
	}
	if err := <-serverResult; err != nil {
		t.Fatal(err)
	}
}
