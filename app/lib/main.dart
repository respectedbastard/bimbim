import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'core/daemon_backend.dart';
import 'core/storage.dart';
import 'core/system.dart';
import 'core/windows_autostart.dart';
import 'l10n/app_localizations.dart';
import 'state/providers.dart';
import 'tray.dart';
import 'ui/app.dart';
import 'ui/exit_dialog.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('ru'));
  final dataDir = await getApplicationSupportDirectory();

  final backend = DaemonBackend();
  final container = ProviderContainer(overrides: [
    backendProvider.overrideWithValue(backend),
    if (Platform.isWindows) autostartProvider.overrideWithValue(WindowsAutostart()),
    killSwitchSupportedProvider.overrideWithValue(!Platform.isWindows),
    serverRepositoryProvider.overrideWithValue(const ServerRepository(KeyringSecretStore())),
    settingsRepositoryProvider.overrideWithValue(SettingsRepository(File('${dataDir.path}/settings.json'))),
  ]);

  final window = WindowManager.instance.getCurrent();
  final navigatorKey = GlobalKey<NavigatorState>();
  TrayController? tray;
  var quitting = false;

  Future<void> quit() async {
    if (quitting) return;
    quitting = true;
    window
      ?..show()
      ..focus();

    if (navigatorKey.currentContext == null) {
      await WidgetsBinding.instance.endOfFrame;
    }
    final context = navigatorKey.currentContext;
    if (context == null || !context.mounted) {
      quitting = false;
      return;
    }
    final connection = container.read(connectionControllerProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ExitDialog(disconnect: connection.disconnectForExit),
    );
    if (confirmed != true) {
      connection.cancelExit();
      quitting = false;
      return;
    }

    try {
      tray?.dispose();
      container.dispose();
      await backend.close().timeout(const Duration(seconds: 2));
    } finally {
      exit(0);
    }
  }

  tray = TrayController.create(container: container, window: window, l10n: l10n, onQuit: quit);

  if (window != null) {
    window
      ..title = l10n.appTitle
      ..minimumSize = const Size(640, 520).toNative()
      ..setSize(const Size(920, 660).toNative(), false);
    window.addListener((event) {
      if (event is WindowCloseRequestedEvent) {
        event.request.cancel();
        if (quitting) return;
        if (tray != null) {
          // Закрытие окна сворачивает приложение в трей.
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

  runApp(UncontrolledProviderScope(container: container, child: VpnApp(navigatorKey: navigatorKey)));
}
