import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/diagnostic_report.dart';
import '../core/vpn_backend.dart';
import '../state/providers.dart';
import 'texts.dart';

class ConnectionDiagnostics extends ConsumerStatefulWidget {
  const ConnectionDiagnostics({super.key, required this.state});

  final VpnState state;

  @override
  ConsumerState<ConnectionDiagnostics> createState() =>
      _ConnectionDiagnosticsState();
}

class _ConnectionDiagnosticsState extends ConsumerState<ConnectionDiagnostics> {
  bool _copying = false;
  bool _copied = false;
  bool _copyFailed = false;

  Future<void> _copy() async {
    setState(() {
      _copying = true;
      _copyFailed = false;
    });
    try {
      final state = widget.state;
      final report = buildDiagnosticReport(state, Platform.operatingSystem);
      var text = report;
      try {
        final versions = await ref.read(backendProvider).versions();
        text =
            '$report\nvpnd: ${versions.daemon}\nsing-box: ${versions.singBox}';
      } on Exception {
        // The connection failure can make version information unavailable.
      }
      if (!mounted) return;
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) setState(() => _copied = true);
    } on PlatformException {
      if (mounted) setState(() => _copyFailed = true);
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final error = widget.state.error!;
    final dns = error.dns;
    return AlertDialog(
      title: Text(l10n.connectionDiagnostics),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.vpnError(error.code)),
          if (dns != null) ...[
            const SizedBox(height: 12),
            Text(
              dns.beforeTunnel
                  ? l10n.diagnosticsDnsBeforeTunnel
                  : l10n.diagnosticsDnsDuringConnection,
            ),
            const SizedBox(height: 8),
            if (dns.interfaces.isEmpty)
              Text(l10n.diagnosticsDnsUnavailable)
            else ...[
              Text(l10n.diagnosticsDnsConfigured),
              for (final link in dns.interfaces)
                Text(
                  '${link.name.isEmpty ? l10n.diagnosticsDnsGlobal : link.name}'
                  '${link.wireGuard ? ' (WireGuard)' : ''} — ${link.servers.join(', ')}',
                ),
              if (dns.interfaces.any((link) => link.wireGuard)) ...[
                const SizedBox(height: 12),
                Text(l10n.diagnosticsWireGuardDns),
              ],
            ],
          ],
          if (_copyFailed) ...[
            const SizedBox(height: 8),
            Text(l10n.diagnosticsCopyFailed),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
        FilledButton.icon(
          onPressed: _copying ? null : _copy,
          icon: const Icon(Icons.copy),
          label: Text(
            _copied && !_copyFailed
                ? l10n.diagnosticsCopied
                : l10n.diagnosticsCopy,
          ),
        ),
      ],
    );
  }
}
