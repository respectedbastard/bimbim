import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/server.dart';
import '../domain/settings.dart';

/// Ключ-значение для секретных данных. На Linux — libsecret (GNOME Keyring).
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

class KeyringSecretStore implements SecretStore {
  const KeyringSecretStore();

  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);
}

class MemorySecretStore implements SecretStore {
  final data = <String, String>{};

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async => data[key] = value;
}

class ServerList {
  const ServerList({this.servers = const [], this.subscriptions = const []});

  final List<ServerEntry> servers;
  final List<Subscription> subscriptions;

  ServerEntry? byId(String? id) {
    for (final s in servers) {
      if (s.id == id) return s;
    }
    return null;
  }
}

/// Серверы и подписки целиком лежат в связке ключей: в них UUID, пароли
/// и токены подписок, поэтому в открытый файл они не пишутся.
class ServerRepository {
  const ServerRepository(this._store);

  final SecretStore _store;
  static const _serversKey = 'servers.v1';
  static const _subscriptionsKey = 'subscriptions.v1';

  Future<ServerList> load() async {
    final servers = await _readList(_serversKey, ServerEntry.fromJson);
    final subscriptions = await _readList(_subscriptionsKey, Subscription.fromJson);
    return ServerList(servers: servers, subscriptions: subscriptions);
  }

  Future<void> save(ServerList list) async {
    await _store.write(_serversKey, jsonEncode(list.servers.map((s) => s.toJson()).toList()));
    await _store.write(_subscriptionsKey, jsonEncode(list.subscriptions.map((s) => s.toJson()).toList()));
  }

  Future<List<T>> _readList<T>(String key, T Function(Map<String, Object?>) fromJson) async {
    final raw = await _store.read(key);
    if (raw == null || raw.isEmpty) return [];
    return (jsonDecode(raw) as List).cast<Map<String, Object?>>().map(fromJson).toList();
  }
}

/// Несекретные настройки — JSON-файл в каталоге данных приложения.
class SettingsRepository {
  const SettingsRepository(this.file);

  final File file;

  Future<AppSettings> load() async {
    try {
      if (!await file.exists()) return const AppSettings();
      return AppSettings.fromJson(jsonDecode(await file.readAsString()) as Map<String, Object?>);
    } on FormatException {
      return const AppSettings();
    }
  }

  Future<void> save(AppSettings settings) async {
    await file.parent.create(recursive: true);
    // Запись через временный файл: при сбое старые настройки не теряются.
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert(settings.toJson()));
    await tmp.rename(file.path);
  }
}
