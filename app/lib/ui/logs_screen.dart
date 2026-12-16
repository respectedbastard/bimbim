import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/vpn_backend.dart';
import '../state/providers.dart';
import 'app.dart';
import 'texts.dart';

class LogsScreen extends ConsumerStatefulWidget {
  const LogsScreen({super.key});

  @override
  ConsumerState<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends ConsumerState<LogsScreen> {
  LogHistory? _selectionHistory;
  bool _clearing = false;

  static String _format(LogLine l) {
    String two(int n) => n.toString().padLeft(2, '0');
    final t = l.time;
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)} ${l.level.padRight(5)} ${l.message}';
  }

  Future<void> _clear() async {
    setState(() => _clearing = true);
    try {
      await ref.read(backendProvider).clearLogs();
    } on BackendException catch (error) {
      if (mounted) showMessage(context, context.l10n.commandError(error));
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    ref.listen(logsProvider, (previous, next) {
      if (previous?.value?.revision != next.value?.revision) {
        _selectionHistory = null;
      }
    });
    final live = ref.watch(logsProvider).value ?? const LogHistory(0, []);
    final frozen = _selectionHistory;
    final history = frozen != null && frozen.revision == live.revision
        ? frozen
        : live;
    final logs = history.lines;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.logs),
        actions: [
          IconButton(
            tooltip: l10n.logsCopyAll,
            icon: const Icon(Icons.copy),
            onPressed: logs.isEmpty
                ? null
                : () => Clipboard.setData(
                    ClipboardData(text: logs.map(_format).join('\n')),
                  ),
          ),
          IconButton(
            tooltip: l10n.logsClear,
            icon: const Icon(Icons.delete_outline),
            onPressed: live.lines.isEmpty || _clearing ? null : _clear,
          ),
        ],
      ),
      body: logs.isEmpty
          ? Center(child: Text(l10n.logsEmpty))
          : SingleChildScrollView(
              reverse: true,
              padding: const EdgeInsets.all(12),
              child: SelectableText.rich(
                key: ValueKey(history.revision),
                TextSpan(
                  children: [
                    for (var i = 0; i < logs.length; i++)
                      TextSpan(
                        text: '${i == 0 ? '' : '\n'}${_format(logs[i])}',
                        style: TextStyle(
                          color: switch (logs[i].level) {
                            'ERROR' => scheme.error,
                            'WARN' => scheme.tertiary,
                            _ => null,
                          },
                        ),
                      ),
                  ],
                ),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                onSelectionChanged: (selection, _) {
                  // Live entries must not shift the text while it is selected.
                  final next = selection.isCollapsed ? null : history;
                  if (_selectionHistory != next) {
                    setState(() => _selectionHistory = next);
                  }
                },
              ),
            ),
    );
  }
}
