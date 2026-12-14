import 'package:flutter/material.dart';

import 'texts.dart';

class ExitDialog extends StatefulWidget {
  const ExitDialog({super.key, required this.disconnect});

  final Future<void> Function() disconnect;

  @override
  State<ExitDialog> createState() => _ExitDialogState();
}

class _ExitDialogState extends State<ExitDialog> {
  bool _disconnecting = false;
  bool _failed = false;

  Future<void> _confirm() async {
    if (_disconnecting) return;
    setState(() => _disconnecting = true);
    try {
      await widget.disconnect();
    } on Exception {
      if (mounted) {
        setState(() {
          _disconnecting = false;
          _failed = true;
        });
      }
      return;
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopScope(
      canPop: !_disconnecting,
      child: AlertDialog(
        title: Text(l10n.quitTitle),
        content: Text(
          _disconnecting
              ? l10n.quitDisconnecting
              : _failed
              ? l10n.quitDisconnectFailed
              : l10n.quitWarning,
        ),
        actions: [
          TextButton(
            onPressed: _disconnecting
                ? null
                : () => Navigator.of(context).pop(false),
            child: Text(l10n.actionCancel),
          ),
          if (_failed && !_disconnecting)
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.quitAnyway),
            ),
          FilledButton(
            onPressed: _disconnecting ? null : _confirm,
            child: Text(_failed ? l10n.quitRetry : l10n.quitConfirm),
          ),
        ],
      ),
    );
  }
}
