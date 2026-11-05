PROTO_DIR := ../proto

.PHONY: generate l10n test analyze build

generate:
	mkdir -p lib/gen
	protoc -I $(PROTO_DIR) -I /usr/include --dart_out=grpc:lib/gen \
		$(PROTO_DIR)/vpn/v1/daemon.proto /usr/include/google/protobuf/timestamp.proto

l10n:
	flutter gen-l10n

test: generate l10n
	flutter test

analyze: generate l10n
	flutter analyze

build: generate l10n
	flutter build linux --release
