import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/vpn_backend.dart';
import '../state/providers.dart';
import 'app.dart';
import 'connection_diagnostics.dart';
import 'texts.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key, required this.onOpenServers});

  final VoidCallback onOpenServers;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(vpnPhaseProvider);
    final server = ref.watch(selectedServerProvider);
    final ip = ref.watch(externalIpProvider);
    final theme = Theme.of(context);

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!state.isReachable) ...[
                _Banner(
                  icon: state.phase == VpnPhase.accessDenied ? Icons.lock_outline : Icons.link_off,
                  color: theme.colorScheme.error,
                  text: state.phase == VpnPhase.accessDenied
                      ? (Platform.isWindows ? l10n.windowsAccessDeniedHint : l10n.accessDeniedHint)
                      : (Platform.isWindows ? l10n.windowsDaemonUnavailableHint : l10n.daemonUnavailableHint),
                ),
                const SizedBox(height: 24),
              ],
              _PowerButton(state: state, enabled: server != null),
              const SizedBox(height: 16),
              Text(l10n.phase(state.phase), style: theme.textTheme.headlineSmall),
              if (state.phase == VpnPhase.reconnecting && state.reconnectAttempt > 0)
                Text(l10n.homeReconnectAttempt(state.reconnectAttempt), style: theme.textTheme.bodySmall),
              if (state.error != null) ...[
                const SizedBox(height: 12),
                Tooltip(
                  message: state.error!.message,
                  child: Text(
                    l10n.vpnError(state.error!.code),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => ConnectionDiagnostics(state: state),
                  ),
                  icon: const Icon(Icons.info_outline),
                  label: Text(l10n.connectionDiagnostics),
                ),
              ],
              const SizedBox(height: 24),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.dns_outlined),
                      title: Text(server?.name ?? l10n.homeNoServer),
                      subtitle: Text(server != null ? '${server.protocolLabel} · ${server.address}' : l10n.homeServer),
                      trailing: server == null
                          ? TextButton(onPressed: onOpenServers, child: Text(l10n.homeAddServer))
                          : const Icon(Icons.chevron_right),
                      onTap: onOpenServers,
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(Icons.public),
                      title: Text(l10n.homeExternalIp),
                      trailing: SelectableText(switch (ip) {
                        AsyncData(:final value) => value ?? l10n.unknownValue,
                        _ => l10n.unknownValue,
                      }),
                    ),
                    if (state.connectedSince != null) ...[
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.timer_outlined),
                        title: Text(l10n.homeDuration),
                        trailing: _Duration(since: state.connectedSince!),
                      ),
                    ],
                  ],
                ),
              ),
              if (state.killSwitchActive) ...[
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.shield_outlined, size: 16, color: theme.colorScheme.primary),
                    const SizedBox(width: 6),
                    Flexible(child: Text(l10n.homeKillSwitchActive, style: theme.textTheme.bodySmall)),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PowerButton extends ConsumerStatefulWidget {
  const _PowerButton({required this.state, required this.enabled});

  final VpnState state;
  final bool enabled;

  @override
  ConsumerState<_PowerButton> createState() => _PowerButtonState();
}

class _PowerButtonState extends ConsumerState<_PowerButton> {
  bool _busy = false;

  Future<void> _toggle() async {
    setState(() => _busy = true);
    try {
      await ref.read(connectionControllerProvider).toggle();
    } on Exception catch (e) {
      if (mounted) showMessage(context, context.l10n.commandError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final phase = widget.state.phase;
    final active = phase.isActive;
    final color = switch (phase) {
      VpnPhase.connected => scheme.primary,
      VpnPhase.connecting || VpnPhase.reconnecting || VpnPhase.disconnecting => scheme.tertiary,
      _ => scheme.outline,
    };
    final canPress = !_busy &&
        widget.state.isReachable &&
        phase != VpnPhase.disconnecting &&
        (active || widget.enabled);
    final label = active ? context.l10n.actionDisconnect : context.l10n.actionConnect;

    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: label,
        child: SizedBox.square(
          dimension: 160,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (phase == VpnPhase.connecting || phase == VpnPhase.reconnecting || _busy)
                SizedBox.square(dimension: 160, child: CircularProgressIndicator(color: color, strokeWidth: 3)),
              Material(
                shape: CircleBorder(side: BorderSide(color: color, width: 3)),
                color: active ? color.withValues(alpha: 0.12) : Colors.transparent,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: canPress ? _toggle : null,
                  child: SizedBox.square(
                    dimension: 140,
                    child: Icon(Icons.power_settings_new, size: 64, color: canPress ? color : scheme.outlineVariant),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Длительность подключения, обновляется раз в секунду.
class _Duration extends StatefulWidget {
  const _Duration({required this.since});

  final DateTime since;

  @override
  State<_Duration> createState() => _DurationState();
}

class _DurationState extends State<_Duration> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = DateTime.now().difference(widget.since);
    String two(int n) => n.toString().padLeft(2, '0');
    final text = '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
    return Text(text, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]));
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.color, required this.text});

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}
