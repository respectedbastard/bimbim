import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/server.dart';
import '../gen/vpn/v1/daemon.pb.dart';
import '../state/providers.dart';
import 'texts.dart';

enum _Security { none, tls, reality }

enum _TransportType { tcp, ws, grpc, httpUpgrade, http, xhttp }

const _fingerprints = ['chrome', 'firefox', 'edge', 'safari', 'ios', 'android', 'random', 'randomized'];
final _uuidRe = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
final _portRangeRe = RegExp(r'^\d{1,5}(-\d{1,5})?$');

/// Создание и изменение сервера вручную.
class ServerEditScreen extends ConsumerStatefulWidget {
  const ServerEditScreen({super.key, this.server});

  /// null — новый сервер.
  final ServerEntry? server;

  @override
  ConsumerState<ServerEditScreen> createState() => _ServerEditScreenState();
}

class _ServerEditScreenState extends ConsumerState<ServerEditScreen> {
  final _form = GlobalKey<FormState>();
  late final Profile _original = widget.server?.profile.deepCopy() ?? Profile(vless: Vless());

  late Profile_Protocol _protocol =
      _original.whichProtocol() == Profile_Protocol.notSet ? Profile_Protocol.vless : _original.whichProtocol();
  late _Security _security = !_original.vless.hasTls()
      ? _Security.none
      : _original.vless.tls.hasReality()
          ? _Security.reality
          : _Security.tls;
  late _TransportType _transport = switch (_original.vless.transport.whichKind()) {
    Transport_Kind.ws => _TransportType.ws,
    Transport_Kind.grpc => _TransportType.grpc,
    Transport_Kind.httpUpgrade => _TransportType.httpUpgrade,
    Transport_Kind.http => _TransportType.http,
    Transport_Kind.xhttp => _TransportType.xhttp,
    Transport_Kind.notSet => _TransportType.tcp,
  };
  late String _xhttpMode = _original.vless.transport.xhttp.mode.isEmpty
      ? 'auto'
      : _original.vless.transport.xhttp.mode;
  late String _flow = _original.vless.flow;
  late String _fingerprint = _tlsOf(_original).utlsFingerprint;
  late bool _insecure = _tlsOf(_original).insecure;

  late final _name = TextEditingController(text: _original.name);
  late final _server = TextEditingController(text: _original.server);
  late final _port = TextEditingController(text: _original.port == 0 ? '443' : '${_original.port}');
  late final _uuid = TextEditingController(text: _original.vless.uuid);
  late final _sni = TextEditingController(text: _tlsOf(_original).serverName);
  late final _alpn = TextEditingController(text: _tlsOf(_original).alpn.join(','));
  late final _publicKey = TextEditingController(text: _original.vless.tls.reality.publicKey);
  late final _shortId = TextEditingController(text: _original.vless.tls.reality.shortId);
  late final _path = TextEditingController(text: _transportPath(_original.vless.transport));
  late final _host = TextEditingController(text: _transportHost(_original.vless.transport));
  late final _serviceName = TextEditingController(text: _original.vless.transport.grpc.serviceName);
  late final _password = TextEditingController(text: _original.hysteria2.password);
  late final _obfsPassword = TextEditingController(text: _original.hysteria2.obfsPassword);
  late final _ports = TextEditingController(
      text: _original.hysteria2.serverPorts.map((r) => r.replaceAll(':', '-')).join(', '));
  late final _up = TextEditingController(text: '${_original.hysteria2.upMbps}');
  late final _down = TextEditingController(text: '${_original.hysteria2.downMbps}');

  static Tls _tlsOf(Profile p) => p.hasHysteria2() ? p.hysteria2.tls : p.vless.tls;

  static String _transportPath(Transport t) => switch (t.whichKind()) {
        Transport_Kind.ws => t.ws.path,
        Transport_Kind.httpUpgrade => t.httpUpgrade.path,
        Transport_Kind.http => t.http.path,
        Transport_Kind.xhttp => t.xhttp.path,
        _ => '',
      };

  static String _transportHost(Transport t) => switch (t.whichKind()) {
        Transport_Kind.ws => t.ws.host,
        Transport_Kind.httpUpgrade => t.httpUpgrade.host,
        Transport_Kind.http => t.http.host.join(','),
        Transport_Kind.xhttp => t.xhttp.host,
        _ => '',
      };

  @override
  void dispose() {
    for (final c in [
      _name, _server, _port, _uuid, _sni, _alpn, _publicKey, _shortId, _path, _host, _serviceName, //
      _password, _obfsPassword, _ports, _up, _down,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> _split(String s) => s.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  Tls _buildTls(Tls base) {
    final tls = base.deepCopy()
      ..serverName = _sni.text.trim()
      ..insecure = _insecure
      ..utlsFingerprint = _fingerprint;
    tls.alpn
      ..clear()
      ..addAll(_split(_alpn.text));
    return tls;
  }

  Profile _build() {
    final p = Profile(
      id: _original.id.isEmpty ? ref.read(idGeneratorProvider)() : _original.id,
      name: _name.text.trim(),
      server: _server.text.trim().replaceAll(RegExp(r'^\[|\]$'), ''),
      port: int.parse(_port.text.trim()),
    );
    if (_protocol == Profile_Protocol.vless) {
      final v = _original.hasVless() ? _original.vless.deepCopy() : Vless();
      v
        ..uuid = _uuid.text.trim().toLowerCase()
        ..flow = _transport == _TransportType.xhttp ? '' : _flow;
      switch (_security) {
        case _Security.none:
          v.clearTls();
        case _Security.tls:
          v.tls = _buildTls(v.tls)..clearReality();
        case _Security.reality:
          v.tls = _buildTls(v.tls)
            ..insecure = false
            ..reality = Reality(publicKey: _publicKey.text.trim(), shortId: _shortId.text.trim());
      }
      final old = v.transport;
      switch (_transport) {
        case _TransportType.tcp:
          v.clearTransport();
        case _TransportType.ws:
          final ws = old.hasWs() ? old.ws.deepCopy() : WsTransport();
          v.transport = Transport(ws: ws
            ..path = _path.text.trim()
            ..host = _host.text.trim());
        case _TransportType.grpc:
          v.transport = Transport(grpc: GrpcTransport(serviceName: _serviceName.text.trim()));
        case _TransportType.httpUpgrade:
          v.transport = Transport(httpUpgrade: HttpUpgradeTransport(path: _path.text.trim(), host: _host.text.trim()));
        case _TransportType.http:
          v.transport = Transport(http: HttpTransport(path: _path.text.trim(), host: _split(_host.text)));
        case _TransportType.xhttp:
          v.transport = Transport(xhttp: XhttpTransport(
            path: _path.text.trim(),
            host: _host.text.trim(),
            mode: _xhttpMode,
          ));
      }
      p.vless = v;
    } else {
      final h = _original.hasHysteria2() ? _original.hysteria2.deepCopy() : Hysteria2();
      h
        ..password = _password.text
        ..tls = _buildTls(h.tls)
        ..obfsType = _obfsPassword.text.isEmpty ? '' : 'salamander'
        ..obfsPassword = _obfsPassword.text
        ..upMbps = int.tryParse(_up.text.trim()) ?? 0
        ..downMbps = int.tryParse(_down.text.trim()) ?? 0;
      h.serverPorts
        ..clear()
        ..addAll(_split(_ports.text).map((r) => r.contains('-') ? r.replaceAll('-', ':') : '$r:$r'));
      p.hysteria2 = h;
    }
    if (p.name.isEmpty) p.name = '${p.server}:${p.port}';
    return p;
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final entry = ServerEntry(profile: _build(), subscriptionId: widget.server?.subscriptionId);
    await ref.read(serversProvider.notifier).upsert(entry);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    String? required(String? v) => (v == null || v.trim().isEmpty) ? l10n.validationRequired : null;
    String? number(String? v) => int.tryParse(v?.trim() ?? '') == null ? l10n.validationNumber : null;
    final isVless = _protocol == Profile_Protocol.vless;
    final hasTls = !isVless || _security != _Security.none;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.server == null ? l10n.editTitleNew : l10n.editTitle),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(onPressed: _save, child: Text(l10n.actionSave)),
          ),
        ],
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (widget.server?.subscriptionId != null) ...[
              Text(l10n.subscriptionEditNote, style: TextStyle(color: Theme.of(context).colorScheme.tertiary)),
              const SizedBox(height: 16),
            ],
            SegmentedButton<Profile_Protocol>(
              segments: const [
                ButtonSegment(value: Profile_Protocol.vless, label: Text('VLESS')),
                ButtonSegment(value: Profile_Protocol.hysteria2, label: Text('Hysteria2')),
              ],
              selected: {_protocol},
              onSelectionChanged: (s) => setState(() => _protocol = s.first),
            ),
            const SizedBox(height: 16),
            _field(_name, l10n.fieldName),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: _field(_server, l10n.fieldServer, validator: required)),
                const SizedBox(width: 12),
                Expanded(
                  child: _field(_port, l10n.fieldPort, digitsOnly: true, validator: (v) {
                    final n = int.tryParse(v?.trim() ?? '');
                    return n == null || n < 1 || n > 65535 ? l10n.validationPort : null;
                  }),
                ),
              ],
            ),
            if (isVless) ...[
              _field(_uuid, l10n.fieldUuid,
                  validator: (v) => _uuidRe.hasMatch(v?.trim() ?? '') ? null : l10n.validationUuid),
              if (_transport != _TransportType.xhttp)
                _dropdown<String>(l10n.fieldFlow, _flow, {'': l10n.valueNone, 'xtls-rprx-vision': 'xtls-rprx-vision'},
                    (v) => setState(() => _flow = v)),
              _dropdown<_Security>(
                l10n.fieldSecurity,
                _security,
                {_Security.none: l10n.valueNone, _Security.tls: 'TLS', _Security.reality: 'Reality'},
                (v) => setState(() => _security = v),
              ),
            ] else ...[
              _field(_password, l10n.fieldPassword, validator: (v) => (v ?? '').isEmpty ? l10n.validationRequired : null),
            ],
            if (hasTls) ...[
              _Section(l10n.sectionTls),
              _field(_sni, l10n.fieldSni),
              _dropdown<String>(
                l10n.fieldFingerprint,
                _fingerprint,
                {'': l10n.valueDefault, for (final f in _fingerprints) f: f},
                (v) => setState(() => _fingerprint = v),
              ),
              _field(_alpn, l10n.fieldAlpn),
              if (_security == _Security.reality && isVless) ...[
                _field(_publicKey, l10n.fieldPublicKey, validator: required),
                _field(_shortId, l10n.fieldShortId,
                    validator: (v) =>
                        RegExp(r'^[0-9a-fA-F]{0,16}$').hasMatch(v?.trim() ?? '') ? null : l10n.validationHex),
              ] else
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.fieldInsecure),
                  value: _insecure,
                  onChanged: (v) => setState(() => _insecure = v),
                ),
            ],
            if (isVless) ...[
              _Section(l10n.sectionTransport),
              _dropdown<_TransportType>(
                l10n.fieldTransport,
                _transport,
                const {
                  _TransportType.tcp: 'TCP',
                  _TransportType.ws: 'WebSocket',
                  _TransportType.grpc: 'gRPC',
                  _TransportType.httpUpgrade: 'HTTPUpgrade',
                  _TransportType.http: 'HTTP/2',
                  _TransportType.xhttp: 'XHTTP',
                },
                (v) => setState(() => _transport = v),
              ),
              if (_transport == _TransportType.grpc)
                _field(_serviceName, l10n.fieldServiceName)
              else if (_transport != _TransportType.tcp) ...[
                _field(_path, l10n.fieldPath),
                _field(_host, l10n.fieldHost),
                if (_transport == _TransportType.xhttp)
                  _dropdown<String>(
                    l10n.fieldXhttpMode,
                    _xhttpMode,
                    const {
                      'auto': 'auto',
                      'packet-up': 'packet-up',
                      'stream-up': 'stream-up',
                      'stream-one': 'stream-one',
                    },
                    (v) => setState(() => _xhttpMode = v),
                  ),
              ],
            ] else ...[
              _field(_obfsPassword, l10n.fieldObfsPassword),
              _field(_ports, l10n.fieldPorts, validator: (v) {
                final ranges = _split(v ?? '');
                return ranges.every(_portRangeRe.hasMatch) ? null : l10n.validationPorts;
              }),
              Row(
                children: [
                  Expanded(child: _field(_up, l10n.fieldUpMbps, digitsOnly: true, validator: number)),
                  const SizedBox(width: 12),
                  Expanded(child: _field(_down, l10n.fieldDownMbps, digitsOnly: true, validator: number)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _field(TextEditingController c, String label,
      {String? Function(String?)? validator, bool digitsOnly = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        controller: c,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
        validator: validator,
        keyboardType: digitsOnly ? TextInputType.number : null,
        inputFormatters: digitsOnly ? [FilteringTextInputFormatter.digitsOnly] : null,
      ),
    );
  }

  Widget _dropdown<T>(String label, T value, Map<T, String> items, ValueChanged<T> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<T>(
        initialValue: items.containsKey(value) ? value : items.keys.first,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
        items: [for (final e in items.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 12),
      child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
    );
  }
}
