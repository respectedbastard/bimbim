import 'dart:async';
import 'dart:io';

import 'package:grpc/grpc.dart';
import 'package:grpc/service_api.dart' as grpc;

import '../gen/vpn/v1/daemon.pbgrpc.dart' as pb;
import 'vpn_backend.dart';
import 'windows_pipe.dart';

/// [VpnBackend] поверх gRPC к локальной службе vpnd.
class DaemonBackend implements VpnBackend {
  DaemonBackend({this.socketPath = defaultSocket})
      : _channel = Platform.isWindows
            ? ClientTransportConnectorChannel(WindowsPipeConnector(), options: _options)
            : ClientChannel(
                InternetAddress(socketPath, type: InternetAddressType.unix),
                port: 0,
                options: _options,
              ) {
    _client = pb.VpnDaemonClient(_channel);
  }

  static const defaultSocket = '/run/vpnd/vpnd.sock';
  static const _retryDelay = Duration(seconds: 2);
  static const _callTimeout = Duration(seconds: 10);
  static const _options = ChannelOptions(
    credentials: ChannelCredentials.insecure(),
    connectTimeout: Duration(seconds: 3),
    backoffStrategy: _backoff,
  );

  static Duration _backoff(Duration? last) => _retryDelay;

  final String socketPath;
  final grpc.ClientChannel _channel;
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
  Stream<LogLine?> watchLogs() async* {
    while (true) {
      try {
        await for (final e in _client.watchLogs(pb.WatchLogsRequest(includeResetMarkers: true))) {
          yield e.resetMarker
              ? null
              : LogLine(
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
  Future<void> clearLogs() => _call(
        () => _client.clearLogs(pb.ClearLogsRequest(), options: CallOptions(timeout: _callTimeout)),
      );

  @override
  Future<({String daemon, String singBox})> versions() async {
    final version = await _client.getVersion(
      pb.GetVersionRequest(),
      options: CallOptions(timeout: const Duration(seconds: 2)),
    );
    return (daemon: version.daemon, singBox: version.singBox);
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
  Future<void> close() => _channel.terminate();
}
