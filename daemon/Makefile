PROTO_DIR := ../proto
TAGS := with_quic,with_utls
VERSION ?= 0.1.0
SING_BOX_VERSION := $(shell go list -m -f '{{.Version}}' github.com/sagernet/sing-box | sed 's/^v//')
LDFLAGS := -s -w -buildid= \
	-X vpnclient/daemon/internal/version.Daemon=$(VERSION) \
	-X github.com/sagernet/sing-box/constant.Version=$(SING_BOX_VERSION)

.PHONY: all generate build test vet clean

all: build

generate:
	mkdir -p gen
	protoc -I $(PROTO_DIR) -I /usr/include \
		--go_out=gen --go_opt=module=vpnclient/daemon/gen \
		--go-grpc_out=gen --go-grpc_opt=module=vpnclient/daemon/gen \
		$(PROTO_DIR)/vpn/v1/daemon.proto

build: generate
	CGO_ENABLED=0 go build -trimpath -tags "$(TAGS)" -ldflags "$(LDFLAGS)" -o bin/vpnd ./cmd/vpnd
	CGO_ENABLED=0 go build -trimpath -ldflags "-s -w -buildid=" -o bin/vpnctl ./cmd/vpnctl

test: generate
	go test -tags "$(TAGS)" ./...

vet: generate
	go vet -tags "$(TAGS)" ./...

clean:
	rm -rf bin gen
