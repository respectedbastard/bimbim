import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vpnclient/core/storage.dart';
import 'package:vpnclient/core/vpn_backend.dart';
import 'package:vpnclient/ui/app.dart';

import '../fakes.dart';

void main() {
  late Directory dir;
  late FakeBackend backend;
  late MemorySecretStore secrets;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vpnclient_ui');
    backend = FakeBackend();
    secrets = MemorySecretStore();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  /// Даёт завершиться настоящему вводу-выводу (файл настроек) и цепочкам future.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
  }

  Future<ProviderContainer> pumpApp(WidgetTester tester, {bool withServer = true}) async {
    if (withServer) {
      await ServerRepository(secrets).save(const ServerList());
      secrets.data['servers.v1'] =
          '[{"profile":{"id":"s1","name":"Германия","server":"de.example.com","port":443,"hysteria2":{"password":"x"}}}]';
    }
    final container = ProviderContainer(overrides: testOverrides(backend: backend, dir: dir, secrets: secrets));
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const VpnApp()));
    await settle(tester);
    return container;
  }

  testWidgets('подключение и отключение кнопкой', (tester) async {
    await pumpApp(tester);
    expect(find.text('Отключено'), findsOneWidget);
    expect(find.text('Германия'), findsWidgets);
    expect(find.text('198.51.100.7'), findsOneWidget);

    await tester.tap(find.byTooltip('Подключить'));
    await settle(tester);
    expect(find.text('Подключено'), findsOneWidget);
    expect(find.text('Время подключения'), findsOneWidget);
    expect(backend.connects.single.$1.id, 's1');

    await tester.tap(find.byTooltip('Отключить'));
    await settle(tester);
    expect(find.text('Отключено'), findsOneWidget);
    expect(backend.disconnects, 1);
  });

  testWidgets('ошибка демона показывается понятным текстом', (tester) async {
    backend.current = const VpnState(
      phase: VpnPhase.reconnecting,
      reconnectAttempt: 3,
      killSwitchActive: true,
      error: VpnError(VpnErrorCode.handshake, 'tls: bad certificate'),
    );
    await pumpApp(tester);
    expect(find.text('Переподключение…'), findsOneWidget);
    expect(find.text('Попытка 3'), findsOneWidget);
    expect(find.text('Сервер отклонил подключение: ошибка TLS или авторизации'), findsOneWidget);
    expect(find.textContaining('Kill switch включён'), findsOneWidget);
  });

  testWidgets('без связи со службой кнопка недоступна', (tester) async {
    backend.current = VpnState.unavailable;
    await pumpApp(tester);
    expect(
      find.textContaining(Platform.isWindows
          ? 'Проверьте, что служба VpnClient установлена и запущена.'
          : 'systemctl status vpnd.socket'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Подключить'));
    await tester.pump();
    expect(backend.connects, isEmpty);
  });

  testWidgets('отказ в доступе показывает подсказку для платформы', (tester) async {
    backend.current = VpnState.denied;
    await pumpApp(tester);
    expect(find.text('Нет доступа к службе'), findsOneWidget);
    expect(
      find.textContaining(Platform.isWindows
          ? 'из активного локального сеанса Windows'
          : 'только из активного сеанса на этом компьютере'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Подключить'));
    await tester.pump();
    expect(backend.connects, isEmpty);
  });

  testWidgets('без серверов предлагается добавить сервер', (tester) async {
    await pumpApp(tester, withServer: false);
    expect(find.text('Сервер не выбран'), findsOneWidget);
    await tester.tap(find.text('Добавить сервер'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Список пуст'), findsOneWidget);
  });
}
