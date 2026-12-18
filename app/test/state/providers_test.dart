import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vpnclient/core/storage.dart';
import 'package:vpnclient/core/vpn_backend.dart';
import 'package:vpnclient/domain/coexistence.dart';
import 'package:vpnclient/domain/settings.dart';
import 'package:vpnclient/gen/vpn/v1/daemon.pb.dart' as pb;
import 'package:vpnclient/state/providers.dart';

import '../fakes.dart';

void main() {
  late Directory dir;
  late FakeBackend backend;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('vpnclient_test');
    backend = FakeBackend();
  });
  tearDown(() => dir.delete(recursive: true));

  ProviderContainer make({
    MemorySecretStore? secrets,
    http.Client? client,
    FakeAutostart? autostart,
    bool killSwitchSupported = true,
  }) {
    final c = ProviderContainer(
      overrides: [
        ...testOverrides(backend: backend, dir: dir, secrets: secrets, client: client, autostart: autostart),
        killSwitchSupportedProvider.overrideWithValue(killSwitchSupported),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('импорт, выбор и подключение передают профиль и настройки демону', () async {
    final c = make();
    final result = await c.read(serversProvider.notifier).importText(
          'vless://$testUuid@a.com:443?security=tls#first\nhy2://pw@b.com:443#second',
        );
    expect(result.profiles, hasLength(2));
    expect(c.read(selectedServerProvider)?.name, 'first', reason: 'по умолчанию выбран первый');

    await c.read(settingsProvider.notifier).change((s) => s.copyWith(
          routingMode: RoutingMode.bypass,
          bypassDomains: ['example.ru'],
          killSwitch: true,
        ));
    c.listen(vpnPhaseProvider, (_, _) {});
    await c.read(connectionControllerProvider).select('id1');
    await c.read(connectionControllerProvider).connect();

    final (profile, settings) = backend.connects.single;
    expect(profile.name, 'second');
    expect(settings.routingMode, pb.RoutingMode.ROUTING_MODE_BYPASS_LIST);
    expect(settings.bypassDomains, ['example.ru']);
    expect(settings.killSwitch, isTrue);
  });

  test('геопрофиль сохраняет наборы и ручные домены после быстрых изменений', () async {
    final c = make();
    final notifier = c.read(settingsProvider.notifier);
    await Future.wait([
      notifier.change((s) => s.copyWith(routingMode: RoutingMode.geo)),
      notifier.change((s) => s.copyWith(bypassRuleSets: ['geoip-ru', 'geosite-cn'])),
      notifier.change((s) => s.copyWith(bypassDomains: ['office.example'])),
    ]);
    final settings = await c.read(settingsRepositoryProvider).load();
    final request = settings.toConnectionSettings();
    expect(request.routingMode, pb.RoutingMode.ROUTING_MODE_BYPASS_GEO);
    expect(request.bypassRuleSets, ['geoip-ru', 'geosite-cn']);
    expect(request.bypassDomains, ['office.example']);
    expect(settings.copyWith(routingMode: RoutingMode.full).toConnectionSettings().bypassRuleSets, isEmpty);
  });

  test('совместимость сохраняется и отправляется при следующем подключении', () async {
    final c = make();
    await c.read(serversProvider.notifier).importText('vless://$testUuid@a.com:443?security=tls');
    final repo = c.read(settingsRepositoryProvider);
    expect((await repo.load()).toConnectionSettings().hasCoexistence(), isFalse);
    await c.read(settingsProvider.notifier).change((settings) => settings.copyWith(
      coexistence: const CoexistenceSettings(
        enabled: true,
        endpoints: ['udp://203.0.113.8:1194'],
        links: [CoexistenceLink(
          interfaceName: 'tun0', networks: ['10.30.0.0/24'],
          domains: ['office.example'], dns: '10.30.0.2',
        )],
      ),
    ));
    final saved = (await repo.load()).toConnectionSettings().coexistence;
    await c.read(connectionControllerProvider).connect();
    final sent = backend.connects.single.$2.coexistence;
    expect(sent, saved);
    expect(sent.links.single.interfaceName, 'tun0');
    expect(sent.endpoints.single, 'udp://203.0.113.8:1194');
  }, skip: !Platform.isLinux);

  test('на платформе без kill switch профиль подключается с выключенной блокировкой', () async {
    final c = make(killSwitchSupported: false);
    await c.read(serversProvider.notifier).importText('hy2://pw@a.com:443#a');
    await c.read(connectionControllerProvider).connect();

    expect((await c.read(settingsProvider.future)).killSwitch, isTrue);
    expect(backend.connects.single.$2.killSwitch, isFalse);
  });

  test('при включённом VPN выбор другого сервера переподключает', () async {
    final c = make();
    await c.read(serversProvider.notifier).importText('hy2://pw@a.com:443#a\nhy2://pw@b.com:443#b');
    c.listen(vpnPhaseProvider, (_, _) {});
    await c.read(connectionControllerProvider).connect();
    await pumpEventQueue();
    expect(c.read(vpnPhaseProvider).phase, VpnPhase.connected);

    await c.read(connectionControllerProvider).select('id1');
    expect(backend.connects.map((e) => e.$1.name), ['a', 'b']);
  });

  test('выход дожидается начатого подключения и блокирует повторное', () async {
    final c = make();
    final pending = Completer<void>();
    backend.connectDelay = pending.future;
    await c.read(serversProvider.notifier).importText('hy2://pw@a.com:443#a');
    final controller = c.read(connectionControllerProvider);
    final connecting = controller.connect();
    await pumpEventQueue();
    expect(backend.connects, hasLength(1));

    final exiting = controller.disconnectForExit();
    await controller.connect();
    expect(backend.connects, hasLength(1));
    expect(backend.disconnects, 0);

    pending.complete();
    await connecting;
    await exiting;
    expect(backend.disconnects, 1);
    expect(backend.current.phase, VpnPhase.disconnected);
  });

  test('без серверов подключиться нельзя', () async {
    final c = make();
    await c.read(serversProvider.future);
    expect(c.read(connectionControllerProvider).connect(), throwsA(isA<NoServerException>()));
  });

  test('серверы сохраняются в секретном хранилище и переживают перезапуск', () async {
    final secrets = MemorySecretStore();
    await make(secrets: secrets).read(serversProvider.notifier).importText('hy2://secret-pw@a.com:443#a');
    expect(secrets.data.values.join(), contains('secret-pw'));
    expect(dir.listSync().map((f) => File(f.path).readAsStringSync()).join(), isNot(contains('secret-pw')),
        reason: 'секреты не должны попадать в файл настроек');

    final again = make(secrets: secrets);
    expect((await again.read(serversProvider.future)).servers.single.profile.hysteria2.password, 'secret-pw');
  });

  test('обновление подписки заменяет её серверы и сохраняет id совпавших', () async {
    var body = 'hy2://pw@a.com:443#a\nhy2://pw@b.com:443#b';
    final client = MockClient((_) async => http.Response(base64.encode(utf8.encode(body)), 200));
    final c = make(client: client);
    await c.read(serversProvider.notifier).importText('hy2://pw@manual.com:443#manual');
    await c.read(serversProvider.notifier).addSubscription('', 'https://sub.example.com/x');
    var list = await c.read(serversProvider.future);
    final subId = list.subscriptions.single.id;
    expect(list.subscriptions.single.name, 'sub.example.com');
    final idOfB = list.servers.firstWhere((s) => s.name == 'b').id;

    body = 'hy2://pw@b.com:443#b\nhy2://pw@c.com:443#c';
    await c.read(serversProvider.notifier).refreshSubscription(subId);
    list = await c.read(serversProvider.future);
    expect(list.servers.map((s) => s.name), ['manual', 'b', 'c']);
    expect(list.servers.firstWhere((s) => s.name == 'b').id, idOfB);

    await c.read(serversProvider.notifier).deleteSubscription(subId);
    list = await c.read(serversProvider.future);
    expect(list.servers.map((s) => s.name), ['manual']);
    expect(list.subscriptions, isEmpty);
  });

  test('настройки сохраняются в файл, автозапуск меняется только при изменении', () async {
    final autostart = FakeAutostart();
    final c = make(autostart: autostart);
    await c.read(settingsProvider.notifier).change((s) => s.copyWith(launchAtLogin: true, dnsServer: 'tls://dns.google'));
    await c.read(settingsProvider.notifier).change((s) => s.copyWith(ipv6: true));
    expect(autostart.calls, [true]);

    final saved = await SettingsRepository(File('${dir.path}/settings.json')).load();
    expect(saved.dnsServer, 'tls://dns.google');
    expect(saved.ipv6, isTrue);
  });

  test('битый файл настроек не ломает запуск', () async {
    File('${dir.path}/settings.json').writeAsStringSync('{не json');
    expect((await SettingsRepository(File('${dir.path}/settings.json')).load()).killSwitch, isTrue);
    final partial = AppSettings.fromJson({'killSwitch': 'yes', 'routingMode': 'bypass', 'bypassDomains': [1, 'a.ru']});
    expect(partial.killSwitch, isTrue);
    expect(partial.routingMode, RoutingMode.bypass);
    expect(partial.bypassDomains, ['a.ru']);
  });

  test('внешний IP запрашивается в устойчивых состояниях', () async {
    var requests = 0;
    final c = make(client: MockClient((_) async {
      requests++;
      return http.Response('198.51.100.7\n', 200);
    }));
    final initialIp = Completer<String>();
    final clearedIp = Completer<void>();
    final subscription = c.listen(externalIpProvider, (_, state) {
      if (state is! AsyncData<String?>) return;
      final ip = state.value;
      if (ip != null && !initialIp.isCompleted) {
        initialIp.complete(ip);
      } else if (ip == null && initialIp.isCompleted && !clearedIp.isCompleted) {
        clearedIp.complete();
      }
    });
    addTearDown(subscription.close);
    expect(await initialIp.future.timeout(const Duration(seconds: 5)), '198.51.100.7');

    backend.emit(const VpnState(phase: VpnPhase.connecting));
    await clearedIp.future.timeout(const Duration(seconds: 5));
    expect(requests, 1);
  });

  test('автоподключение при запуске', () async {
    final secrets = MemorySecretStore();
    final first = make(secrets: secrets);
    await first.read(serversProvider.notifier).importText('hy2://pw@a.com:443#a');
    await first.read(settingsProvider.notifier).change((s) => s.copyWith(autoConnect: true));

    final c = make(secrets: secrets);
    final connected = backend.watchState().firstWhere(
      (state) => state.phase == VpnPhase.connected,
    );
    c.listen(autoConnectProvider, (_, _) {});
    await connected.timeout(const Duration(seconds: 5));
    expect(backend.connects, hasLength(1));
  });
}
