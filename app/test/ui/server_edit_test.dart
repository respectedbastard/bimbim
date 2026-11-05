import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vpnclient/core/storage.dart';
import 'package:vpnclient/domain/server.dart';
import 'package:vpnclient/import/link_parser.dart';
import 'package:vpnclient/l10n/app_localizations.dart';
import 'package:vpnclient/state/providers.dart';
import 'package:vpnclient/ui/server_edit_screen.dart';

import '../fakes.dart';

void main() {
  testWidgets('изменение имени сохраняет поля, которых нет в форме', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vpnclient_edit');
    addTearDown(() => dir.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: testOverrides(backend: FakeBackend(), dir: dir, secrets: MemorySecretStore()),
    );
    addTearDown(container.dispose);

    final profile = parseLink(
      'vless://$testUuid@cdn.example.com:443?security=tls&sni=cdn.example.com&type=ws'
      '&path=%2Fws%3Fed%3D2048&host=cdn.example.com&packetEncoding=xudp#old',
      id: 'p1',
    );
    final entry = ServerEntry(profile: profile);
    await tester.runAsync(() => container.read(serversProvider.notifier).upsert(entry));

    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: ServerEditScreen(server: entry),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextFormField, 'Название'), 'Новое имя');
    await tester.enterText(find.widgetWithText(TextFormField, 'Порт'), '8443');
    await tester.tap(find.text('Сохранить'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    final saved = container.read(serversProvider).requireValue.servers.single.profile;
    expect(saved.id, 'p1');
    expect(saved.name, 'Новое имя');
    expect(saved.port, 8443);
    expect(saved.vless.uuid, testUuid);
    expect(saved.vless.packetEncoding, 'xudp');
    expect(saved.vless.tls.serverName, 'cdn.example.com');
    expect(saved.vless.transport.ws.path, '/ws');
    expect(saved.vless.transport.ws.maxEarlyData, 2048);
  });
}
