import 'dart:convert';

import '../gen/vpn/v1/daemon.pb.dart';

enum LinkErrorKind {
  unsupportedScheme,
  malformed,
  missingField,
  unsupportedTransport,
  unsupportedSecurity,
  invalidValue,
}

class LinkParseException implements Exception {
  const LinkParseException(this.kind, [this.detail = '']);

  final LinkErrorKind kind;
  final String detail;

  @override
  String toString() => 'LinkParseException(${kind.name}: $detail)';
}

/// Разбирает share-ссылку `vless://`, `hysteria2://` или `hy2://` в профиль.
/// [id] — идентификатор нового профиля.
Profile parseLink(String link, {required String id}) {
  final parts = _splitLink(link.trim());
  final profile = switch (parts.scheme) {
    'vless' => _parseVless(parts),
    'hysteria2' || 'hy2' => _parseHysteria2(parts),
    _ => throw LinkParseException(LinkErrorKind.unsupportedScheme, parts.scheme),
  };
  profile.id = id;
  if (profile.name.isEmpty) {
    final host = profile.server.contains(':') ? '[${profile.server}]' : profile.server;
    profile.name = '$host:${profile.port}';
  }
  return profile;
}

/// Части ссылки. Разбор ручной: `Uri.parse` не принимает списки портов
/// Hysteria2 (`host:443,20000-30000`) и превращает `+` в query в пробел.
class _LinkParts {
  _LinkParts(this.scheme, this.userInfo, this.host, this.portSpec, this.query, this.name);

  final String scheme;
  final String userInfo;
  final String host;
  final String portSpec;
  final Map<String, String> query;
  final String name;

  String? param(String key) {
    final v = query[key];
    return v == null || v.isEmpty ? null : v;
  }

  bool flag(String key) => const {'1', 'true', 'yes'}.contains(query[key]?.toLowerCase());
}

_LinkParts _splitLink(String link) {
  final schemeEnd = link.indexOf('://');
  if (schemeEnd <= 0) {
    throw const LinkParseException(LinkErrorKind.malformed, 'scheme');
  }
  final scheme = link.substring(0, schemeEnd).toLowerCase();
  if (!const {'vless', 'hysteria2', 'hy2'}.contains(scheme)) {
    throw LinkParseException(LinkErrorKind.unsupportedScheme, scheme);
  }
  var rest = link.substring(schemeEnd + 3);

  var name = '';
  final hash = rest.indexOf('#');
  if (hash >= 0) {
    name = _decode(rest.substring(hash + 1)).trim();
    rest = rest.substring(0, hash);
  }
  final query = <String, String>{};
  final q = rest.indexOf('?');
  if (q >= 0) {
    for (final pair in rest.substring(q + 1).split('&')) {
      if (pair.isEmpty) continue;
      final eq = pair.indexOf('=');
      final key = _decode(eq < 0 ? pair : pair.substring(0, eq));
      query[key] = eq < 0 ? '' : _decode(pair.substring(eq + 1));
    }
    rest = rest.substring(0, q);
  }
  // Путь в ссылках не используется, кроме завершающего «/».
  final slash = rest.indexOf('/');
  if (slash >= 0) rest = rest.substring(0, slash);

  final at = rest.lastIndexOf('@');
  if (at <= 0) {
    throw const LinkParseException(LinkErrorKind.missingField, 'userinfo');
  }
  final userInfo = _decode(rest.substring(0, at));
  final hostPort = rest.substring(at + 1);

  String host;
  String portSpec;
  if (hostPort.startsWith('[')) {
    final close = hostPort.indexOf(']');
    if (close < 0 || close + 1 >= hostPort.length || hostPort[close + 1] != ':') {
      throw const LinkParseException(LinkErrorKind.malformed, 'host');
    }
    host = hostPort.substring(1, close);
    portSpec = hostPort.substring(close + 2);
  } else {
    final colon = hostPort.lastIndexOf(':');
    if (colon <= 0) {
      throw const LinkParseException(LinkErrorKind.missingField, 'port');
    }
    host = hostPort.substring(0, colon);
    portSpec = hostPort.substring(colon + 1);
  }
  if (host.isEmpty) {
    throw const LinkParseException(LinkErrorKind.missingField, 'host');
  }
  return _LinkParts(scheme, userInfo, host.toLowerCase(), portSpec, query, name);
}

String _decode(String s) {
  try {
    return Uri.decodeComponent(s);
  } on ArgumentError {
    return s;
  } on FormatException {
    return s;
  }
}

int _parsePort(String s) {
  final port = int.tryParse(s);
  if (port == null || port < 1 || port > 65535) {
    throw LinkParseException(LinkErrorKind.invalidValue, 'port $s');
  }
  return port;
}

final _uuidRe = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

const _fingerprints = {
  'chrome', 'firefox', 'edge', 'safari', '360', 'qq', 'ios', 'android', 'random', 'randomized', //
};

Profile _parseVless(_LinkParts p) {
  if (!_uuidRe.hasMatch(p.userInfo)) {
    throw const LinkParseException(LinkErrorKind.invalidValue, 'uuid');
  }
  final encryption = p.param('encryption');
  if (encryption != null && encryption != 'none') {
    throw LinkParseException(LinkErrorKind.unsupportedSecurity, 'encryption=$encryption');
  }
  final vless = Vless(uuid: p.userInfo.toLowerCase());

  final flow = p.param('flow');
  if (flow != null) {
    // Xray допускает суффикс -udp443; sing-box знает только базовый flow.
    final normalized = flow.replaceAll('-udp443', '');
    if (normalized != 'xtls-rprx-vision') {
      throw LinkParseException(LinkErrorKind.unsupportedSecurity, 'flow=$flow');
    }
    vless.flow = normalized;
  }
  final packetEncoding = p.param('packetEncoding');
  if (packetEncoding != null && packetEncoding != 'none') {
    if (packetEncoding != 'xudp' && packetEncoding != 'packetaddr') {
      throw LinkParseException(LinkErrorKind.invalidValue, 'packetEncoding=$packetEncoding');
    }
    vless.packetEncoding = packetEncoding;
  }

  switch (p.param('security') ?? 'none') {
    case 'none':
      break;
    case 'tls':
      vless.tls = _tls(p);
    case 'reality':
      final pbk = p.param('pbk');
      if (pbk == null) {
        throw const LinkParseException(LinkErrorKind.missingField, 'pbk');
      }
      final sid = p.param('sid') ?? '';
      if (!RegExp(r'^[0-9a-fA-F]{0,16}$').hasMatch(sid)) {
        throw const LinkParseException(LinkErrorKind.invalidValue, 'sid');
      }
      vless.tls = _tls(p)..reality = Reality(publicKey: pbk, shortId: sid);
    case final other:
      throw LinkParseException(LinkErrorKind.unsupportedSecurity, other);
  }

  final transport = _transport(p);
  if (transport?.hasXhttp() == true && vless.flow.isNotEmpty) {
    throw const LinkParseException(LinkErrorKind.unsupportedSecurity, 'XHTTP flow');
  }

  if (transport != null) vless.transport = transport;

  return Profile(
    name: p.name,
    server: p.host,
    port: _parsePort(p.portSpec),
    vless: vless,
  );
}

Tls _tls(_LinkParts p) {
  final tls = Tls();
  final sni = p.param('sni') ?? p.param('peer');
  if (sni != null) tls.serverName = sni;
  if (p.flag('allowInsecure') || p.flag('insecure')) tls.insecure = true;
  final alpn = p.param('alpn');
  if (alpn != null) {
    tls.alpn.addAll(alpn.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty));
  }
  final fp = p.param('fp');
  if (fp != null && fp != 'none') {
    if (!_fingerprints.contains(fp)) {
      throw LinkParseException(LinkErrorKind.invalidValue, 'fp=$fp');
    }
    tls.utlsFingerprint = fp;
  }
  return tls;
}

Transport? _transport(_LinkParts p) {
  final type = p.param('type') ?? 'tcp';
  switch (type) {
    case 'tcp' || 'raw':
      final header = p.param('headerType');
      if (header != null && header != 'none') {
        throw LinkParseException(LinkErrorKind.unsupportedTransport, 'tcp headerType=$header');
      }
      return null;
    case 'ws':
      final ws = WsTransport();
      var path = p.param('path') ?? '/';
      // Xray передаёт early data в пути: /ws?ed=2048.
      final edMatch = RegExp(r'[?&]ed=(\d+)').firstMatch(path);
      if (edMatch != null) {
        ws.maxEarlyData = int.parse(edMatch.group(1)!);
        ws.earlyDataHeaderName = 'Sec-WebSocket-Protocol';
        path = path.replaceFirst(RegExp(r'[?&]ed=\d+'), '');
      }
      ws.path = path;
      final host = p.param('host');
      if (host != null) ws.host = host;
      return Transport(ws: ws);
    case 'grpc':
      return Transport(grpc: GrpcTransport(serviceName: p.param('serviceName') ?? ''));
    case 'httpupgrade':
      return Transport(
        httpUpgrade: HttpUpgradeTransport(path: p.param('path') ?? '/', host: p.param('host') ?? ''),
      );
    case 'xhttp' || 'splithttp':
      final mode = p.param('mode') ?? 'auto';
      if (!{'auto', 'packet-up', 'stream-up', 'stream-one'}.contains(mode)) {
        throw const LinkParseException(LinkErrorKind.invalidValue, 'mode');
      }
      final extra = p.param('extra');
      if (extra != null && extra.isNotEmpty) {
        try {
          final decoded = jsonDecode(extra);
          if (decoded is! Map || decoded.isNotEmpty) {
            throw const LinkParseException(LinkErrorKind.unsupportedTransport, 'XHTTP extra');
          }
        } on FormatException {
          throw const LinkParseException(LinkErrorKind.invalidValue, 'extra');
        }
      }
      return Transport(xhttp: XhttpTransport(
        path: p.param('path') ?? '/',
        host: p.param('host') ?? '',
        mode: mode,
      ));
    case 'http' || 'h2':
      final hosts = (p.param('host') ?? '').split(',').map((s) => s.trim()).where((s) => s.isNotEmpty);
      return Transport(http: HttpTransport(path: p.param('path') ?? '/', host: hosts));
    default:
      throw LinkParseException(LinkErrorKind.unsupportedTransport, type);
  }
}

Profile _parseHysteria2(_LinkParts p) {
  if (p.userInfo.isEmpty) {
    throw const LinkParseException(LinkErrorKind.missingField, 'password');
  }
  final hy2 = Hysteria2(password: p.userInfo);

  // Порт: «443», «443,20000-30000» или «20000-30000».
  int? port;
  final hopping = <String>[];
  for (final segment in p.portSpec.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty)) {
    final range = RegExp(r'^(\d+)-(\d+)$').firstMatch(segment);
    if (range != null) {
      final start = _parsePort(range.group(1)!);
      final end = _parsePort(range.group(2)!);
      if (start > end) {
        throw LinkParseException(LinkErrorKind.invalidValue, 'port range $segment');
      }
      port ??= start;
      hopping.add('$start:$end');
    } else {
      final single = _parsePort(segment);
      port ??= single;
      if (p.portSpec.contains(',') || p.portSpec.contains('-')) hopping.add('$single:$single');
    }
  }
  if (port == null) {
    throw const LinkParseException(LinkErrorKind.missingField, 'port');
  }
  final mport = p.param('mport');
  if (mport != null) {
    for (final segment in mport.split(',')) {
      final m = RegExp(r'^(\d+)(?:-(\d+))?$').firstMatch(segment.trim());
      if (m == null) {
        throw LinkParseException(LinkErrorKind.invalidValue, 'mport=$mport');
      }
      final start = _parsePort(m.group(1)!);
      final end = m.group(2) != null ? _parsePort(m.group(2)!) : start;
      hopping.add('$start:$end');
    }
  }
  hy2.serverPorts.addAll(hopping);

  final tls = Tls();
  final sni = p.param('sni') ?? p.param('peer');
  if (sni != null) tls.serverName = sni;
  if (p.flag('insecure') || p.flag('allowInsecure')) tls.insecure = true;
  final alpn = p.param('alpn');
  if (alpn != null) tls.alpn.addAll(alpn.split(',').where((s) => s.isNotEmpty));
  hy2.tls = tls;

  final obfs = p.param('obfs');
  if (obfs != null && obfs != 'none') {
    if (obfs != 'salamander') {
      throw LinkParseException(LinkErrorKind.unsupportedSecurity, 'obfs=$obfs');
    }
    final password = p.param('obfs-password');
    if (password == null) {
      throw const LinkParseException(LinkErrorKind.missingField, 'obfs-password');
    }
    hy2
      ..obfsType = 'salamander'
      ..obfsPassword = password;
  }
  final up = _mbps(p.param('upmbps') ?? p.param('up'));
  final down = _mbps(p.param('downmbps') ?? p.param('down'));
  if (up != null) hy2.upMbps = up;
  if (down != null) hy2.downMbps = down;

  return Profile(name: p.name, server: p.host, port: port, hysteria2: hy2);
}

/// «100», «100 mbps», «100mbps» → 100.
int? _mbps(String? s) {
  if (s == null) return null;
  final m = RegExp(r'^\s*(\d+)\s*(mbps)?\s*$', caseSensitive: false).firstMatch(s);
  return m == null ? null : int.parse(m.group(1)!);
}
