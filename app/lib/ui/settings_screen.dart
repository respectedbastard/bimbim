import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/settings.dart';
import '../state/providers.dart';
import 'advanced_settings_screen.dart';
import 'logs_screen.dart';
import 'texts.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.watch(settingsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.navSettings)),
      body: switch (settings) {
        AsyncData(:final value) => _SettingsList(settings: value),
        AsyncError(:final error) => Center(child: Text(l10n.storageError(error.toString()))),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _SettingsList extends ConsumerWidget {
  const _SettingsList({required this.settings});

  final AppSettings settings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    void change(AppSettings Function(AppSettings) f) => ref.read(settingsProvider.notifier).change(f);
    final killSwitchSupported = ref.watch(killSwitchSupportedProvider);
    final active = ref.watch(vpnPhaseProvider.select((s) => s.phase.isActive));

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        if (active)
          ListTile(
            leading: Icon(Icons.info_outline, color: theme.colorScheme.tertiary),
            title: Text(l10n.settingsApplyHint, style: TextStyle(color: theme.colorScheme.tertiary)),
            dense: true,
          ),
        _Header(l10n.sectionRouting),
        RadioGroup<RoutingMode>(
          groupValue: settings.routingMode,
          onChanged: (v) => change((s) => s.copyWith(routingMode: v)),
          child: Column(
            children: [
              RadioListTile(value: RoutingMode.full, title: Text(l10n.routingFull)),
              RadioListTile(value: RoutingMode.bypass, title: Text(l10n.routingBypass)),
              RadioListTile(value: RoutingMode.geo, title: Text(l10n.routingGeo)),
            ],
          ),
        ),
        if (settings.routingMode != RoutingMode.full)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: _TextSetting(
              value: settings.bypassDomains.join('\n'),
              label: l10n.bypassDomains,
              helper: l10n.bypassDomainsHint,
              maxLines: 8,
              onSave: (v) => change((s) => s.copyWith(
                    bypassDomains: v.split('\n').map((d) => d.trim()).where((d) => d.isNotEmpty).toList(),
                  )),
            ),
          ),
        if (settings.routingMode == RoutingMode.geo)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.routingGeoRules, style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(l10n.routingGeoRulesHint, style: theme.textTheme.bodySmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (id, label) in [
                      ('geoip-ru', l10n.routingGeoIpRu),
                      ('geosite-ru', l10n.routingGeoSiteRu),
                      ('geoip-cn', l10n.routingGeoIpCn),
                      ('geosite-cn', l10n.routingGeoSiteCn),
                    ])
                      FilterChip(
                        label: Text(label),
                        selected: settings.bypassRuleSets.contains(id),
                        onSelected: (enabled) => change((current) {
                          final selected = current.bypassRuleSets.toSet();
                          if (enabled) {
                            selected.add(id);
                          } else {
                            selected.remove(id);
                          }
                          return current.copyWith(bypassRuleSets: selected.toList());
                        }),
                      ),
                  ],
                ),
              ],
            ),
          ),
        _Header(l10n.sectionDns),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: _TextSetting(
            value: settings.dnsServer,
            label: l10n.dnsServer,
            helper: l10n.dnsServerHint(AppSettings.defaultDnsServer),
            onSave: (v) => change((s) => s.copyWith(dnsServer: v.trim())),
          ),
        ),
        _Header(l10n.sectionConnection),
        SwitchListTile(
          title: Text(l10n.killSwitch),
          subtitle: Text(killSwitchSupported ? l10n.killSwitchHint : l10n.killSwitchUnavailable),
          value: killSwitchSupported && settings.killSwitch,
          onChanged: killSwitchSupported ? (v) => change((s) => s.copyWith(killSwitch: v)) : null,
        ),
        SwitchListTile(
          title: Text(l10n.autoReconnect),
          value: settings.autoReconnect,
          onChanged: (v) => change((s) => s.copyWith(autoReconnect: v)),
        ),
        SwitchListTile(
          title: Text(l10n.ipv6),
          subtitle: Text(l10n.ipv6Hint),
          value: settings.ipv6,
          onChanged: (v) => change((s) => s.copyWith(ipv6: v)),
        ),
        _Header(l10n.sectionApp),
        SwitchListTile(
          title: Text(l10n.autoConnect),
          value: settings.autoConnect,
          onChanged: (v) => change((s) => s.copyWith(autoConnect: v)),
        ),
        SwitchListTile(
          title: Text(l10n.launchAtLogin),
          value: settings.launchAtLogin,
          onChanged: (v) => change((s) => s.copyWith(launchAtLogin: v)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: _TextSetting(
            value: settings.externalIpUrl,
            label: l10n.externalIpUrl,
            helper: l10n.externalIpUrlHint,
            onSave: (v) => change((s) => s.copyWith(
                  externalIpUrl: v.trim().isEmpty ? AppSettings.defaultExternalIpUrl : v.trim(),
                )),
          ),
        ),
        const Divider(),
        if (Platform.isLinux)
          ListTile(
            leading: const Icon(Icons.tune),
            title: Text(l10n.advancedSettings),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => AdvancedSettingsScreen(settings: settings.coexistence),
            )),
          ),
        ListTile(
          leading: const Icon(Icons.receipt_long_outlined),
          title: Text(l10n.logs),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const LogsScreen())),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
    );
  }
}

/// Текстовая настройка: сохраняется через полсекунды после последнего изменения.
class _TextSetting extends StatefulWidget {
  const _TextSetting({
    required this.value,
    required this.label,
    required this.onSave,
    this.helper,
    this.maxLines = 1,
  });

  final String value;
  final String label;
  final String? helper;
  final int maxLines;
  final ValueChanged<String> onSave;

  @override
  State<_TextSetting> createState() => _TextSettingState();
}

class _TextSettingState extends State<_TextSetting> {
  late final _controller = TextEditingController(text: widget.value);
  Timer? _debounce;

  @override
  void dispose() {
    if (_debounce?.isActive ?? false) {
      _debounce!.cancel();
      widget.onSave(_controller.text);
    }
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _controller,
      minLines: 1,
      maxLines: widget.maxLines,
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.helper,
        helperMaxLines: 3,
        border: const OutlineInputBorder(),
      ),
      onChanged: (v) {
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 500), () => widget.onSave(v));
      },
    );
  }
}
