import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vpnclient/core/storage.dart';
import 'package:vpnclient/core/system.dart';
import 'package:vpnclient/core/vpn_backend.dart';
import 'package:vpnclient/gen/vpn/v1/daemon.pb.dart' as pb;
import 'package:vpnclient/state/providers.dart';

/// Демон в памяти: подключение сразу переводит его в CONNECTED.
class FakeBackend implements VpnBackend {
  final _subscribers = <StreamController<VpnState>>{};
  VpnState current = const VpnState(phase: VpnPhase.disconnected);
  final connects = <(pb.Profile, pb.ConnectionSettings)>[];
  int disconnects = 0;
  Object? connectError;
  Future<void>? connectDelay;

  void emit(VpnState s) {
    current = s;
    for (final c in _subscribers) {
      c.add(s);
    }
  }

  /// Как настоящий демон: подписчик сразу получает текущее состояние,
  /// а затем каждое изменение без пропусков.
  @override
  Stream<VpnState> watchState() {
    late final StreamController<VpnState> c;
    c = StreamController<VpnState>(
      onListen: () {
        c.add(current);
        _subscribers.add(c);
      },
      onCancel: () => _subscribers.remove(c),
    );
    return c.stream;
  }

  @override
  Stream<LogLine?> watchLogs() => const Stream.empty();

  @override
  Future<void> clearLogs() async {}

  @override
  Future<({String daemon, String singBox})> versions() async => (daemon: 'test', singBox: 'test');

  @override
  Future<void> connect(pb.Profile profile, pb.ConnectionSettings settings) async {
    if (connectError != null) throw connectError!;
    connects.add((profile, settings));
    if (connectDelay case final delay?) await delay;
    emit(VpnState(phase: VpnPhase.connected, profileId: profile.id, connectedSince: DateTime.now()));
  }

  @override
  Future<void> disconnect() async {
    disconnects++;
    emit(const VpnState(phase: VpnPhase.disconnected));
  }

  @override
  Future<void> close() async {
    for (final c in _subscribers) {
      await c.close();
    }
  }
}

class FakeAutostart extends Autostart {
  FakeAutostart() : super(home: '/nonexistent', executable: '/bin/true');
  final calls = <bool>[];

  @override
  Future<void> set(bool enabled) async => calls.add(enabled);
}

const testUuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';

List<Override> testOverrides({
  required FakeBackend backend,
  required Directory dir,
  MemorySecretStore? secrets,
  http.Client? client,
  FakeAutostart? autostart,
}) {
  var n = 0;
  return [
    backendProvider.overrideWithValue(backend),
    serverRepositoryProvider.overrideWithValue(ServerRepository(secrets ?? MemorySecretStore())),
    settingsRepositoryProvider.overrideWithValue(SettingsRepository(File('${dir.path}/settings.json'))),
    httpClientProvider.overrideWithValue(client ?? MockClient((_) async => http.Response('198.51.100.7', 200))),
    autostartProvider.overrideWithValue(autostart ?? FakeAutostart()),
    idGeneratorProvider.overrideWithValue(() => 'id${n++}'),
  ];
}
