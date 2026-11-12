import 'dart:async';
import 'dart:io';

import 'package:grpc/grpc.dart';

import '../gen/vpn/v1/daemon.pbgrpc.dart' as pb;
import 'vpn_backend.dart';

/// [VpnBackend] поверх gRPC к демону vpnd через Unix-сокет.
class DaemonBackend implements VpnBackend {
  DaemonBackend({this.socketPath = defaultSocket})
      : _channel = ClientChannel(
          InternetAddress(socketPath, type: InternetAddressType.unix),
          port: 0,
          options: const ChannelOptions(
            credentials: ChannelCredentials.insecure(),
            connectTimeout: Duration(seconds: 3),
            backoffStrategy: _backoff,
          ),
        ) {
    _client = pb.VpnDaemonClient(_channel);
  }

  static const defaultSocket = '/run/vpnd/vpnd.sock';
  static const _retryDelay = Duration(seconds: 2);
  static const _callTimeout = Duration(seconds: 10);

  static Duration _backoff(Duration? last) => _retryDelay;

  final String socketPath;
  final ClientChannel _channel;
  late final pb.VpnDaemonClient _client;

  @override
  Stream<VpnState> watchState() async* {
    while (true) {
      var state = VpnState.unavailable;
      try {
        await for (final status in _client.watchStatus(pb.WatchStatusRequest())) {
          yield VpnState.fromProto(status);
        }
      } on GrpcError catch (e) {
        // Демон перезапускается или недоступен — ниже повторим подключение.
        if (e.code == StatusCode.permissionDenied) state = VpnState.denied;
      }
      yield state;
      await Future<void>.delayed(_retryDelay);
    }
  }

  @override
  Stream<LogLine> watchLogs() async* {
    while (true) {
      try {
        await for (final e in _client.watchLogs(pb.WatchLogsRequest())) {
          yield LogLine(
            e.time.toDateTime().toLocal(),
            e.level.name.replaceFirst('LOG_LEVEL_', ''),
            e.message,
          );
        }
      } on GrpcError {
        // см. watchState
      }
      await Future<void>.delayed(_retryDelay);
    }
  }

  @override
  Future<void> connect(pb.Profile profile, pb.ConnectionSettings settings) => _call(
        () => _client.connect(
          pb.ConnectRequest(profile: profile, settings: settings),
          options: CallOptions(timeout: _callTimeout),
        ),
      );

  @override
  Future<void> disconnect() => _call(
        () => _client.disconnect(pb.DisconnectRequest(), options: CallOptions(timeout: _callTimeout)),
      );

  Future<void> _call(Future<Object> Function() call) async {
    try {
      await call();
    } on GrpcError catch (e) {
      throw BackendException(
        e.message ?? e.codeName,
        invalidProfile: e.code == StatusCode.invalidArgument,
        unavailable: e.code == StatusCode.unavailable || e.code == StatusCode.deadlineExceeded,
        denied: e.code == StatusCode.permissionDenied,
      );
    }
  }

  @override
  Future<void> close() => _channel.shutdown();
}
