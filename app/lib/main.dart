import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'core/daemon_backend.dart';
import 'core/storage.dart';
import 'core/system.dart';
import 'l10n/app_localizations.dart';
import 'state/providers.dart';
import 'tray.dart';
import 'ui/app.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('ru'));
  final dataDir = await getApplicationSupportDirectory();

  final backend = DaemonBackend();
  final container = ProviderContainer(overrides: [
    backendProvider.overrideWithValue(backend),
    serverRepositoryProvider.overrideWithValue(const ServerRepository(KeyringSecretStore())),
    settingsRepositoryProvider.overrideWithValue(SettingsRepository(File('${dataDir.path}/settings.json'))),
  ]);

  final window = WindowManager.instance.getCurrent();
  TrayController? tray;

  Future<void> quit() async {
    // Выход из приложения выключает VPN: иначе туннель остался бы без интерфейса управления.
    if (container.read(vpnPhaseProvider).phase.isActive) {
      try {
        await container.read(connectionControllerProvider).disconnect().timeout(const Duration(seconds: 5));
      } on Object {
        // Выходим в любом случае; демон продолжит работу.
      }
    }
    tray?.dispose();
    await backend.close();
    exit(0);
  }

  tray = TrayController.create(container: container, window: window, l10n: l10n, onQuit: quit);

  if (window != null) {
    window
      ..title = l10n.appTitle
      ..minimumSize = const Size(640, 520).toNative()
      ..setSize(const Size(920, 660).toNative(), false);
    window.addListener((event) {
      if (event is WindowCloseRequestedEvent) {
        if (tray != null) {
          // Закрытие окна сворачивает приложение в трей.
          event.request.cancel();
          window.hide();
        } else {
          unawaited(quit());
        }
      }
    });
    if (args.contains(Autostart.minimizedArg) && tray != null) {
      window.hide();
    } else {
      window
        ..center()
        ..show();
    }
  }

  runApp(UncontrolledProviderScope(container: container, child: const VpnApp()));
}
