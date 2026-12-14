import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vpnclient/l10n/app_localizations.dart';
import 'package:vpnclient/ui/exit_dialog.dart';

void main() {
  testWidgets('выход ждёт отключения, при сбое можно отменить', (tester) async {
    var disconnect = Completer<void>();
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showDialog<bool>(
                context: context,
                builder: (_) => ExitDialog(disconnect: () => disconnect.future),
              );
            },
            child: const Text('Выход'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Выход'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отключить и выйти'));
    await tester.pump();
    expect(find.text('Отключаем VPN…'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Отмена'))
          .onPressed,
      isNull,
    );
    expect(result, isNull);

    disconnect.completeError(TimeoutException('vpnd did not respond'));
    await tester.pumpAndSettle();
    expect(find.text('Повторить'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(result, isFalse);

    disconnect = Completer<void>();
    await tester.tap(find.text('Выход'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отключить и выйти'));
    await tester.pump();
    disconnect.complete();
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });
}
