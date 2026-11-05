import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart' show Window;

import 'core/vpn_backend.dart';
import 'l10n/app_localizations.dart';
import 'state/providers.dart';
import 'ui/texts.dart';

/// Иконка в системном трее: статус и быстрые действия.
/// На Linux клики по самой иконке не приходят, всё управление — через меню.
class TrayController {
  TrayController._(this._container, this._window, this._l10n, this._icon, this._status, this._toggle);

  static TrayController? create({
    required ProviderContainer container,
    required Window? window,
    required AppLocalizations l10n,
    required Future<void> Function() onQuit,
  }) {
    final icon = TrayIcon.create();
    final menu = Menu.create();
    MenuItem? item(String label) => MenuItem.createWithLabelAndType(label, MenuItemType.normal);
    final status = item('');
    final toggle = item(l10n.actionConnect);
    final open = item(l10n.trayOpen);
    final quit = item(l10n.trayQuit);
    if (icon == null || menu == null || status == null || toggle == null || open == null || quit == null) {
      return null; // трей недоступен (например, нет поддержки AppIndicator)
    }
    status.isEnabled = false;
    menu
      ..addItem(status)
      ..addSeparator()
      ..addItem(toggle)
      ..addItem(open)
      ..addSeparator()
      ..addItem(quit);

    final c = TrayController._(container, window, l10n, icon, status, toggle);
    toggle.addListener((e) {
      if (e is MenuItemClickedEvent) unawaited(c._onToggle());
    });
    open.addListener((e) {
      if (e is MenuItemClickedEvent) c.showWindow();
    });
    quit.addListener((e) {
      if (e is MenuItemClickedEvent) unawaited(onQuit());
    });
    icon
      ..setContextMenu(menu)
      ..setContextMenuTrigger(ContextMenuTrigger.clicked)
      ..setVisible(true);

    c._subscription = container.listen(vpnPhaseProvider, (_, s) => c._update(s), fireImmediately: true);
    return c;
  }

  final ProviderContainer _container;
  final Window? _window;
  final AppLocalizations _l10n;
  final TrayIcon _icon;
  final MenuItem _status;
  final MenuItem _toggle;
  ProviderSubscription<VpnState>? _subscription;
  String? _iconName;

  void _update(VpnState state) {
    final phase = state.phase;
    final iconName = switch (phase) {
      VpnPhase.connected => 'connected',
      VpnPhase.connecting || VpnPhase.reconnecting || VpnPhase.disconnecting => 'connecting',
      _ => 'disconnected',
    };
    if (iconName != _iconName) {
      _icon.icon = ImageAsset.fromAsset('assets/tray/$iconName.png');
      _iconName = iconName;
    }
    final text = _l10n.phase(phase);
    _icon.setTooltip('${_l10n.appTitle}: $text');
    _status.label = _l10n.trayStatus(text);
    _toggle
      ..label = phase.isActive ? _l10n.actionDisconnect : _l10n.actionConnect
      ..isEnabled = phase != VpnPhase.daemonUnavailable && phase != VpnPhase.disconnecting;
  }

  Future<void> _onToggle() async {
    try {
      await _container.read(connectionControllerProvider).toggle();
    } on Exception {
      // Без сервера или демона подключиться нельзя — покажем окно с причиной.
      showWindow();
    }
  }

  void showWindow() {
    _window
      ?..show()
      ..focus();
  }

  void dispose() {
    _subscription?.close();
    _icon.dispose();
  }
}
