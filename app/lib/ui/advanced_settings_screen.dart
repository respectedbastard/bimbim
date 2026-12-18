import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/coexistence.dart';
import '../state/providers.dart';
import 'texts.dart';

class AdvancedSettingsScreen extends ConsumerStatefulWidget {
  const AdvancedSettingsScreen({super.key, required this.settings});

  final CoexistenceSettings? settings;

  @override
  ConsumerState<AdvancedSettingsScreen> createState() =>
      _AdvancedSettingsScreenState();
}

class _AdvancedSettingsScreenState
    extends ConsumerState<AdvancedSettingsScreen> {
  final _form = GlobalKey<FormState>();
  late bool _enabled = widget.settings?.enabled ?? false;
  late String _bootstrap = widget.settings?.bootstrapDns ?? '';
  late String _endpoints = widget.settings?.endpoints.join('\n') ?? '';
  late final _links = [...?widget.settings?.links];
  bool _saving = false;

  Future<void> _editLink([int? index]) async {
    final link = await showDialog<CoexistenceLink>(
      context: context,
      builder: (_) => _LinkDialog(
        existing: index == null ? null : _links[index],
        usedInterfaces: {
          for (final (i, link) in _links.indexed)
            if (i != index) link.interfaceName,
        },
      ),
    );
    if (!mounted || link == null) return;
    setState(() {
      if (index == null) {
        _links.add(link);
      } else {
        _links[index] = link;
      }
    });
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final next = CoexistenceSettings(
      enabled: _enabled,
      bootstrapDns: _bootstrap.trim(),
      endpoints: _entries(_endpoints),
      links: List.unmodifiable(_links),
    );
    setState(() => _saving = true);
    try {
      await ref
          .read(settingsProvider.notifier)
          .change((settings) => settings.copyWith(coexistence: next));
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.advancedSaveError(error.toString())),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.advancedSettings)),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.coexistenceEnabled),
              subtitle: Text(l10n.coexistenceHint),
              value: _enabled,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _enabled = value),
            ),
            if (_enabled) ...[
              const SizedBox(height: 16),
              for (final (i, link) in _links.indexed)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(link.interfaceName),
                  subtitle: link.domains.isEmpty
                      ? null
                      : Text(link.domains.join(', ')),
                  trailing: IconButton(
                    tooltip: l10n.coexistenceRemoveLink,
                    icon: const Icon(Icons.delete_outline),
                    onPressed: _saving
                        ? null
                        : () => setState(() => _links.removeAt(i)),
                  ),
                  onTap: _saving ? null : () => _editLink(i),
                ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: _saving ? null : () => _editLink(),
                  icon: const Icon(Icons.add),
                  label: Text(l10n.coexistenceAddLink),
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                initialValue: _endpoints,
                enabled: !_saving,
                minLines: 2,
                maxLines: 5,
                decoration: _decoration(
                  l10n.coexistenceEndpoints,
                  l10n.coexistenceEndpointsHint,
                ),
                onChanged: (value) => _endpoints = value,
                validator: (_) => _entries(_endpoints).every(_validEndpoint)
                    ? null
                    : l10n.coexistenceBadEndpoint,
              ),
              const SizedBox(height: 16),
              TextFormField(
                initialValue: _bootstrap,
                enabled: !_saving,
                decoration: _decoration(
                  l10n.coexistenceBootstrap,
                  l10n.coexistenceBootstrapHint,
                ),
                onChanged: (value) => _bootstrap = value,
                validator: (_) {
                  final raw = _bootstrap.trim();
                  final uri = Uri.tryParse(raw);
                  return raw.isEmpty ||
                          (uri != null &&
                              {'https', 'tls'}.contains(uri.scheme) &&
                              InternetAddress.tryParse(uri.host) != null)
                      ? null
                      : l10n.coexistenceBadBootstrap;
                },
              ),
            ],
            const SizedBox(height: 24),
            Text(l10n.settingsApplyHint),
            const SizedBox(height: 12),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(l10n.advancedSave),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LinkDialog extends StatefulWidget {
  const _LinkDialog({required this.existing, required this.usedInterfaces});

  final CoexistenceLink? existing;
  final Set<String> usedInterfaces;

  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  final _form = GlobalKey<FormState>();
  late String _interface = widget.existing?.interfaceName ?? '';
  late String _networks = widget.existing?.networks.join('\n') ?? '';
  late String _domains = widget.existing?.domains.join('\n') ?? '';
  late String _dns = widget.existing?.dns ?? '';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(
        widget.existing == null
            ? l10n.coexistenceAddLink
            : l10n.coexistenceEditLink,
      ),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                autofocus: true,
                initialValue: _interface,
                decoration: _decoration(
                  l10n.coexistenceInterface,
                  l10n.coexistenceInterfaceHint,
                ),
                onChanged: (value) => _interface = value.trim(),
                validator: (_) =>
                    RegExp(r'^[a-zA-Z0-9_.-]{1,15}$').hasMatch(_interface) &&
                        !{'lo', 'vpn0'}.contains(_interface) &&
                        !widget.usedInterfaces.contains(_interface)
                    ? null
                    : l10n.coexistenceBadInterface,
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: _networks,
                maxLines: 4,
                minLines: 1,
                decoration: _decoration(
                  l10n.coexistenceNetworks,
                  l10n.coexistenceNetworksHint,
                ),
                onChanged: (value) => _networks = value,
                validator: (_) {
                  final networks = _entries(_networks);
                  if (networks.isEmpty && _dns.isEmpty) {
                    return l10n.coexistenceMissingNetwork;
                  }
                  return networks.every(_validNetwork)
                      ? null
                      : l10n.coexistenceBadNetwork;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: _domains,
                maxLines: 4,
                minLines: 1,
                decoration: _decoration(
                  l10n.coexistenceDomains,
                  l10n.coexistenceDomainsHint,
                ),
                onChanged: (value) => _domains = value,
                validator: (_) => _entries(_domains).every(_validDomain)
                    ? null
                    : l10n.coexistenceBadDomain,
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: _dns,
                decoration: _decoration(
                  l10n.coexistenceDns,
                  l10n.coexistenceDnsHint,
                ),
                onChanged: (value) => _dns = value.trim(),
                validator: (_) {
                  final hasDomains = _entries(_domains).isNotEmpty;
                  if (!hasDomains && _dns.isNotEmpty) {
                    return l10n.coexistenceMissingDomain;
                  }
                  if (hasDomains && InternetAddress.tryParse(_dns) == null) {
                    return l10n.coexistenceBadDns;
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            Navigator.pop(
              context,
              CoexistenceLink(
                interfaceName: _interface,
                networks: _entries(_networks),
                domains: _entries(_domains),
                dns: _dns,
              ),
            );
          },
          child: Text(l10n.advancedSave),
        ),
      ],
    );
  }
}

InputDecoration _decoration(String label, String hint) => InputDecoration(
  labelText: label,
  helperText: hint,
  helperMaxLines: 3,
  border: const OutlineInputBorder(),
);

List<String> _entries(String value) => value
    .split(RegExp(r'[\s,]+'))
    .where((entry) => entry.isNotEmpty)
    .toSet()
    .toList();

bool _validEndpoint(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      {'udp', 'tcp'}.contains(uri.scheme) &&
      InternetAddress.tryParse(uri.host) != null &&
      uri.hasPort &&
      uri.port > 0 &&
      uri.port <= 65535 &&
      uri.userInfo.isEmpty &&
      uri.path.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment;
}

bool _validNetwork(String value) {
  final parts = value.split('/');
  if (parts.length != 2) return false;
  final address = InternetAddress.tryParse(parts[0]);
  final prefix = int.tryParse(parts[1]);
  return address != null &&
      prefix != null &&
      prefix >= 2 &&
      prefix <= address.rawAddress.length * 8;
}

bool _validDomain(String value) =>
    RegExp(r'^(?:\*?\.)?[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*\.?$')
        .hasMatch(value);
