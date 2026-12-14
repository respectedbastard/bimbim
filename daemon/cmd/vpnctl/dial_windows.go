package main

import (
	"context"
	"net"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	"vpnclient/daemon/internal/wincontrol"
)

const defaultSocket = wincontrol.PipePath

func dial(socket string) (*grpc.ClientConn, error) {
	return grpc.NewClient("passthrough:///vpnclient",
		grpc.WithTransportCredentials(insecure.NewCredentials()),
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) {
			return wincontrol.Dial(ctx, socket)
		}),
	)
}
