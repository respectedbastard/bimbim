import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/vpn_backend.dart';
import '../state/providers.dart';
import 'texts.dart';

class LogsScreen extends ConsumerWidget {
  const LogsScreen({super.key});

  static String _format(LogLine l) {
    String two(int n) => n.toString().padLeft(2, '0');
    final t = l.time;
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)} ${l.level.padRight(5)} ${l.message}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final logs = ref.watch(logsProvider).value ?? const <LogLine>[];
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.logs),
        actions: [
          IconButton(
            tooltip: MaterialLocalizations.of(context).copyButtonLabel,
            icon: const Icon(Icons.copy),
            onPressed: logs.isEmpty
                ? null
                : () => Clipboard.setData(ClipboardData(text: logs.map(_format).join('\n'))),
          ),
        ],
      ),
      body: logs.isEmpty
          ? Center(child: Text(l10n.logsEmpty))
          : ListView.builder(
              reverse: true,
              padding: const EdgeInsets.all(12),
              itemCount: logs.length,
              itemBuilder: (context, i) {
                final line = logs[logs.length - 1 - i];
                return SelectableText(
                  _format(line),
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    color: switch (line.level) {
                      'ERROR' => scheme.error,
                      'WARN' => scheme.tertiary,
                      _ => null,
                    },
                  ),
                );
              },
            ),
    );
  }
}
