import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/storage.dart';
import '../domain/server.dart';
import '../import/importer.dart';
import '../state/providers.dart';
import 'app.dart';
import 'server_edit_screen.dart';
import 'texts.dart';

class ServersScreen extends ConsumerWidget {
  const ServersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final servers = ref.watch(serversProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.navServers),
        actions: [
          PopupMenuButton<_AddAction>(
            tooltip: l10n.serversAdd,
            icon: const Icon(Icons.add),
            onSelected: (action) => _onAdd(context, ref, action),
            itemBuilder: (_) => [
              PopupMenuItem(value: _AddAction.links, child: _MenuRow(Icons.link, l10n.addFromLink)),
              PopupMenuItem(value: _AddAction.file, child: _MenuRow(Icons.file_open_outlined, l10n.addFromFile)),
              PopupMenuItem(value: _AddAction.subscription, child: _MenuRow(Icons.rss_feed, l10n.addSubscription)),
              PopupMenuItem(value: _AddAction.manual, child: _MenuRow(Icons.edit_outlined, l10n.addManual)),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: switch (servers) {
        AsyncData(:final value) => _ServerList(list: value),
        AsyncError(:final error) => Center(child: Text(l10n.storageError(error.toString()))),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }

  Future<void> _onAdd(BuildContext context, WidgetRef ref, _AddAction action) async {
    switch (action) {
      case _AddAction.links:
        final clipboard = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
        if (!context.mounted) return;
        final text = await showDialog<String>(
          context: context,
          builder: (_) => _LinksDialog(initial: clipboard.contains('://') ? clipboard.trim() : ''),
        );
        if (text != null && context.mounted) {
          await _import(context, () => ref.read(serversProvider.notifier).importText(text));
        }
      case _AddAction.file:
        final file = await openFile(acceptedTypeGroups: [
          XTypeGroup(label: context.l10n.fileTypeLinks, extensions: const ['txt', 'conf', 'list']),
          const XTypeGroup(label: '*', extensions: ['*']),
        ]);
        if (file == null || !context.mounted) return;
        final String text;
        try {
          text = await file.readAsString();
        } on Exception catch (e) {
          if (context.mounted) showMessage(context, context.l10n.fileReadError(e.toString()));
          return;
        }
        if (context.mounted) {
          await _import(context, () => ref.read(serversProvider.notifier).importText(text));
        }
      case _AddAction.subscription:
        final result = await showDialog<(String, String)>(context: context, builder: (_) => const _SubscriptionDialog());
        if (result != null && context.mounted) {
          await _import(context, () => ref.read(serversProvider.notifier).addSubscription(result.$1, result.$2));
        }
      case _AddAction.manual:
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ServerEditScreen()));
    }
  }
}

enum _AddAction { links, file, subscription, manual }

/// Выполняет импорт и показывает итог: сколько добавлено и какие строки не разобраны.
Future<void> _import(BuildContext context, Future<ImportResult> Function() run) async {
  final l10n = context.l10n;
  final ImportResult result;
  try {
    result = await run();
  } on SubscriptionException catch (e) {
    if (context.mounted) showMessage(context, l10n.subscriptionError(e.message));
    return;
  } on Exception catch (e) {
    if (context.mounted) showMessage(context, l10n.storageError(e.toString()));
    return;
  }
  if (!context.mounted) return;
  if (result.errors.isEmpty) {
    showMessage(context, l10n.importResult(result.profiles.length));
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l10n.importResult(result.profiles.length)),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.importErrors(result.errors.length)),
              const SizedBox(height: 8),
              for (final e in result.errors)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(l10n.importErrorLine(e.line, l10n.linkError(e.error)),
                      style: Theme.of(context).textTheme.bodySmall),
                ),
            ],
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.actionClose))],
    ),
  );
}

class _ServerList extends ConsumerWidget {
  const _ServerList({required this.list});

  final ServerList list;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    if (list.servers.isEmpty && list.subscriptions.isEmpty) {
      return Center(
        child: Padding(padding: const EdgeInsets.all(24), child: Text(l10n.serversEmpty, textAlign: TextAlign.center)),
      );
    }
    final selected = ref.watch(selectedServerProvider)?.id;
    final manual = list.servers.where((s) => s.subscriptionId == null).toList();
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        if (manual.isNotEmpty) ...[
          _SectionHeader(title: l10n.manualServers),
          for (final s in manual) _ServerTile(server: s, selected: s.id == selected),
        ],
        for (final sub in list.subscriptions) ...[
          _SubscriptionHeader(subscription: sub),
          for (final s in list.servers.where((s) => s.subscriptionId == sub.id))
            _ServerTile(server: s, selected: s.id == selected),
        ],
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.subtitle, this.trailing});

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      title: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
      subtitle: subtitle != null ? Text(subtitle!) : null,
      trailing: trailing,
      dense: true,
    );
  }
}

class _SubscriptionHeader extends ConsumerStatefulWidget {
  const _SubscriptionHeader({required this.subscription});

  final Subscription subscription;

  @override
  ConsumerState<_SubscriptionHeader> createState() => _SubscriptionHeaderState();
}

class _SubscriptionHeaderState extends ConsumerState<_SubscriptionHeader> {
  bool _refreshing = false;

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    await _import(context, () => ref.read(serversProvider.notifier).refreshSubscription(widget.subscription.id));
    if (mounted) setState(() => _refreshing = false);
  }

  Future<void> _delete() async {
    final l10n = context.l10n;
    if (await _confirm(context, l10n.deleteSubscriptionConfirm(widget.subscription.name))) {
      await ref.read(serversProvider.notifier).deleteSubscription(widget.subscription.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final updated = widget.subscription.updatedAt;
    return _SectionHeader(
      title: widget.subscription.name,
      subtitle: updated != null ? l10n.subscriptionUpdated(updated) : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: l10n.actionRefresh,
            onPressed: _refreshing ? null : _refresh,
            icon: _refreshing
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
          ),
          IconButton(tooltip: l10n.actionDelete, onPressed: _delete, icon: const Icon(Icons.delete_outline)),
        ],
      ),
    );
  }
}

class _ServerTile extends ConsumerWidget {
  const _ServerTile({required this.server, required this.selected});

  final ServerEntry server;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return ListTile(
      leading: Icon(selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
          color: selected ? Theme.of(context).colorScheme.primary : null),
      title: Text(server.name),
      subtitle: Text('${server.protocolLabel} · ${server.address}'),
      selected: selected,
      onTap: () async {
        try {
          await ref.read(connectionControllerProvider).select(server.id);
        } on Exception catch (e) {
          if (context.mounted) showMessage(context, l10n.commandError(e));
        }
      },
      trailing: PopupMenuButton<String>(
        onSelected: (action) async {
          if (action == 'edit') {
            Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ServerEditScreen(server: server)));
          } else if (await _confirm(context, l10n.deleteServerConfirm(server.name))) {
            await ref.read(serversProvider.notifier).delete(server.id);
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(value: 'edit', child: _MenuRow(Icons.edit_outlined, l10n.actionEdit)),
          PopupMenuItem(value: 'delete', child: _MenuRow(Icons.delete_outline, l10n.actionDelete)),
        ],
      ),
    );
  }
}

Future<bool> _confirm(BuildContext context, String question) async {
  final l10n = context.l10n;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      content: Text(question),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.actionCancel)),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(l10n.actionDelete)),
      ],
    ),
  );
  return ok ?? false;
}

class _MenuRow extends StatelessWidget {
  const _MenuRow(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) =>
      Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(text)]);
}

class _LinksDialog extends StatefulWidget {
  const _LinksDialog({required this.initial});

  final String initial;

  @override
  State<_LinksDialog> createState() => _LinksDialogState();
}

class _LinksDialogState extends State<_LinksDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.importLinksTitle),
      content: SizedBox(
        width: 560,
        child: TextField(
          controller: _controller,
          autofocus: true,
          minLines: 4,
          maxLines: 10,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          decoration: InputDecoration(hintText: l10n.importLinksHint, border: const OutlineInputBorder()),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.actionCancel)),
        ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => FilledButton(
            onPressed: _controller.text.trim().isEmpty ? null : () => Navigator.pop(context, _controller.text),
            child: Text(l10n.actionImport),
          ),
        ),
      ],
    );
  }
}

class _SubscriptionDialog extends StatefulWidget {
  const _SubscriptionDialog();

  @override
  State<_SubscriptionDialog> createState() => _SubscriptionDialogState();
}

class _SubscriptionDialogState extends State<_SubscriptionDialog> {
  final _name = TextEditingController();
  final _url = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  bool get _valid {
    final uri = Uri.tryParse(_url.text.trim());
    return uri != null && (uri.isScheme('https') || uri.isScheme('http')) && uri.host.isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.subscriptionTitle),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _url,
              autofocus: true,
              decoration: InputDecoration(labelText: l10n.subscriptionUrl, hintText: 'https://'),
            ),
            const SizedBox(height: 12),
            TextField(controller: _name, decoration: InputDecoration(labelText: l10n.subscriptionName)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.actionCancel)),
        ListenableBuilder(
          listenable: _url,
          builder: (context, _) => FilledButton(
            onPressed: _valid ? () => Navigator.pop(context, (_name.text, _url.text)) : null,
            child: Text(l10n.actionAdd),
          ),
        ),
      ],
    );
  }
}
