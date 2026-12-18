import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../core/storage.dart';
import '../core/system.dart';
import '../core/vpn_backend.dart';
import '../domain/server.dart';
import '../domain/settings.dart';
import '../gen/vpn/v1/daemon.pb.dart' as pb;
import '../import/importer.dart';

// Зависимости от платформы подставляются в main() и в тестах.
final backendProvider = Provider<VpnBackend>((ref) => throw UnimplementedError());
final serverRepositoryProvider = Provider<ServerRepository>((ref) => throw UnimplementedError());
final settingsRepositoryProvider = Provider<SettingsRepository>((ref) => throw UnimplementedError());
final autostartProvider = Provider<AppAutostart>((ref) => Autostart());
final killSwitchSupportedProvider = Provider<bool>((ref) => true);
final httpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});
final idGeneratorProvider = Provider<String Function()>((ref) => const Uuid().v4);

Duration? _noRetry(int count, Object error) => null;

final vpnStateProvider = StreamProvider<VpnState>(
  (ref) => ref.watch(backendProvider).watchState(),
  retry: _noRetry,
);

/// Текущее состояние VPN; до первого ответа демона — «нет связи».
final vpnPhaseProvider = Provider<VpnState>(
  (ref) => ref.watch(vpnStateProvider).value ?? VpnState.unavailable,
);

class LogHistory {
  const LogHistory(this.revision, this.lines);

  final int revision;
  final List<LogLine> lines;
}

final logsProvider = StreamProvider.autoDispose<LogHistory>((ref) async* {
  const limit = 1000;
  final lines = <LogLine>[];
  var revision = 0;
  await for (final line in ref.watch(backendProvider).watchLogs()) {
    if (line == null) {
      lines.clear();
      revision++;
    } else {
      lines.add(line);
      if (lines.length > limit) lines.removeAt(0);
    }
    yield LogHistory(revision, List.unmodifiable(lines));
  }
});

// ---------- Настройки ----------

class SettingsNotifier extends AsyncNotifier<AppSettings> {
  Future<void> _pendingChanges = Future.value();

  @override
  Future<AppSettings> build() => ref.watch(settingsRepositoryProvider).load();

  Future<void> change(AppSettings Function(AppSettings) f) {
    final operation = _pendingChanges.then((_) async {
      final previous = await future;
      final next = f(previous);
      state = AsyncData(next);
      await ref.read(settingsRepositoryProvider).save(next);
      if (next.launchAtLogin != previous.launchAtLogin) {
        await ref.read(autostartProvider).set(next.launchAtLogin);
      }
    });
    _pendingChanges = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }
}

final settingsProvider = AsyncNotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new, retry: _noRetry);

// ---------- Серверы ----------

class ServersNotifier extends AsyncNotifier<ServerList> {
  @override
  Future<ServerList> build() => ref.watch(serverRepositoryProvider).load();

  String _newId() => ref.read(idGeneratorProvider)();

  Future<void> _save(ServerList list) async {
    state = AsyncData(list);
    await ref.read(serverRepositoryProvider).save(list);
  }

  /// Добавляет серверы, разобранные из ссылок; возвращает результат разбора.
  Future<ImportResult> importText(String text) async {
    final result = parseLinks(text, newId: _newId);
    if (result.profiles.isNotEmpty) {
      final list = await future;
      await _save(ServerList(
        servers: [...list.servers, ...result.profiles.map((p) => ServerEntry(profile: p))],
        subscriptions: list.subscriptions,
      ));
    }
    return result;
  }

  Future<void> upsert(ServerEntry entry) async {
    final list = await future;
    final exists = list.servers.any((s) => s.id == entry.id);
    await _save(ServerList(
      servers: exists ? [for (final s in list.servers) s.id == entry.id ? entry : s] : [...list.servers, entry],
      subscriptions: list.subscriptions,
    ));
  }

  Future<void> delete(String id) async {
    final list = await future;
    await _save(ServerList(
      servers: list.servers.where((s) => s.id != id).toList(),
      subscriptions: list.subscriptions,
    ));
  }

  Future<ImportResult> addSubscription(String name, String url) async {
    final result = await fetchSubscription(url, client: ref.read(httpClientProvider), newId: _newId);
    final sub = Subscription(id: _newId(), name: name.trim().isEmpty ? Uri.parse(url).host : name.trim(), url: url.trim(),
        updatedAt: DateTime.now());
    final list = await future;
    await _save(ServerList(
      servers: [...list.servers, ...result.profiles.map((p) => ServerEntry(profile: p, subscriptionId: sub.id))],
      subscriptions: [...list.subscriptions, sub],
    ));
    return result;
  }

  /// Перезагружает подписку. Серверы, совпавшие по адресу и имени, сохраняют
  /// свои id, чтобы не сбрасывался выбранный сервер.
  Future<ImportResult> refreshSubscription(String id) async {
    var list = await future;
    final sub = list.subscriptions.firstWhere((s) => s.id == id);
    final result = await fetchSubscription(sub.url, client: ref.read(httpClientProvider), newId: _newId);
    list = await future;
    final old = {for (final s in list.servers.where((s) => s.subscriptionId == id)) _key(s.profile): s.id};
    final fresh = [
      for (final p in result.profiles)
        ServerEntry(profile: p..id = old[_key(p)] ?? p.id, subscriptionId: id),
    ];
    final servers = <ServerEntry>[];
    var inserted = false;
    for (final s in list.servers) {
      if (s.subscriptionId != id) {
        servers.add(s);
      } else if (!inserted) {
        servers.addAll(fresh);
        inserted = true;
      }
    }
    if (!inserted) servers.addAll(fresh);
    await _save(ServerList(
      servers: servers,
      subscriptions: [for (final s in list.subscriptions) s.id == id ? s.copyWith(updatedAt: DateTime.now()) : s],
    ));
    return result;
  }

  Future<void> deleteSubscription(String id) async {
    final list = await future;
    await _save(ServerList(
      servers: list.servers.where((s) => s.subscriptionId != id).toList(),
      subscriptions: list.subscriptions.where((s) => s.id != id).toList(),
    ));
  }

  static String _key(pb.Profile p) => '${p.name}|${p.server}|${p.port}';
}

final serversProvider = AsyncNotifierProvider<ServersNotifier, ServerList>(ServersNotifier.new, retry: _noRetry);

/// Выбранный сервер; если выбор не сделан или сервер удалён — первый в списке.
final selectedServerProvider = Provider<ServerEntry?>((ref) {
  final servers = ref.watch(serversProvider).value?.servers ?? const [];
  final id = ref.watch(settingsProvider.select((s) => s.value?.selectedServerId));
  for (final s in servers) {
    if (s.id == id) return s;
  }
  return servers.isEmpty ? null : servers.first;
});

// ---------- Подключение ----------

class NoServerException implements Exception {
  const NoServerException();
}

class ConnectionController {
  ConnectionController(this._ref);

  final Ref _ref;
  final _pendingConnections = <Future<void>>{};
  bool _exiting = false;

  Future<void> connect() async {
    if (_exiting) return;
    final operation = _connect();
    _pendingConnections.add(operation);
    try {
      await operation;
    } finally {
      _pendingConnections.remove(operation);
    }
  }

  Future<void> _connect() async {
    final server = _ref.read(selectedServerProvider);
    if (server == null) throw const NoServerException();
    final settings = await _ref.read(settingsProvider.future);
    if (_exiting) return;
    final killSwitchSupported = _ref.read(killSwitchSupportedProvider);
    await _ref.read(backendProvider).connect(
          server.profile,
          settings.toConnectionSettings(
            killSwitchSupported: killSwitchSupported,
            coexistenceSupported: Platform.isLinux,
          ),
        );
  }

  Future<void> disconnect() => _ref.read(backendProvider).disconnect();

  Future<void> disconnectForExit() async {
    _exiting = true;
    // Finish any Connect RPC already in flight before sending Disconnect.
    await Future.wait(_pendingConnections.map(
      (operation) => operation.then<void>((_) {}, onError: (Object _) {}),
    ));
    await disconnect();
  }

  void cancelExit() => _exiting = false;

  Future<void> toggle() {
    final phase = _ref.read(vpnPhaseProvider).phase;
    return phase.isActive ? disconnect() : connect();
  }

  /// Выбирает сервер; если VPN включён — сразу переключается на него.
  Future<void> select(String serverId) async {
    await _ref.read(settingsProvider.notifier).change((s) => s.copyWith(selectedServerId: () => serverId));
    if (_ref.read(vpnPhaseProvider).phase.isActive) await connect();
  }
}

final connectionControllerProvider = Provider<ConnectionController>(ConnectionController.new);

/// Внешний IP. Запрашивается только в устойчивых состояниях: во время
/// подключения запрос всё равно бы не прошёл (kill switch) или показал бы старый адрес.
final externalIpProvider = FutureProvider<String?>((ref) async {
  final phase = ref.watch(vpnPhaseProvider.select((s) => s.phase));
  if (phase != VpnPhase.connected && phase != VpnPhase.disconnected) return null;
  final url = ref.watch(settingsProvider.select((s) => s.value?.externalIpUrl));
  if (url == null || url.isEmpty) return null;
  return fetchExternalIp(ref.read(httpClientProvider), url);
}, retry: _noRetry);

/// Автоподключение при запуске: срабатывает один раз, когда демон впервые
/// сообщил, что VPN выключен.
final autoConnectProvider = Provider<void>((ref) {
  var done = false;
  ref.listen(vpnPhaseProvider, (_, state) async {
    if (done || !state.isReachable) return;
    done = true;
    if (state.phase != VpnPhase.disconnected) return;
    final settings = await ref.read(settingsProvider.future);
    await ref.read(serversProvider.future);
    if (settings.autoConnect && ref.read(selectedServerProvider) != null) {
      try {
        await ref.read(connectionControllerProvider).connect();
      } on Exception {
        // Ошибка будет видна в статусе демона.
      }
    }
  }, fireImmediately: true);
});
