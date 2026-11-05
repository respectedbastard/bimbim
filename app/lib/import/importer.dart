import 'dart:convert';

import 'package:http/http.dart' as http;

import '../gen/vpn/v1/daemon.pb.dart';
import 'link_parser.dart';

class ImportError {
  const ImportError(this.line, this.text, this.error);

  /// Номер строки, начиная с 1.
  final int line;
  final String text;
  final LinkParseException error;
}

class ImportResult {
  const ImportResult(this.profiles, this.errors);

  final List<Profile> profiles;
  final List<ImportError> errors;
}

/// Разбирает текст со ссылками (по одной в строке) или подписку в base64.
ImportResult parseLinks(String text, {required String Function() newId}) {
  final decoded = _maybeBase64(text.trim()) ?? text;
  final profiles = <Profile>[];
  final errors = <ImportError>[];
  final lines = const LineSplitter().convert(decoded);
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) continue;
    try {
      profiles.add(parseLink(line, id: newId()));
    } on LinkParseException catch (e) {
      errors.add(ImportError(i + 1, line, e));
    }
  }
  return ImportResult(profiles, errors);
}

/// Подписки обычно отдают список ссылок в base64 (иногда base64url без паддинга).
String? _maybeBase64(String text) {
  if (text.isEmpty || text.contains('://')) return null;
  final compact = text.replaceAll(RegExp(r'\s'), '');
  if (!RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(compact)) return null;
  try {
    final normalized = base64.normalize(compact.replaceAll('-', '+').replaceAll('_', '/'));
    return utf8.decode(base64.decode(normalized));
  } on FormatException {
    return null;
  }
}

class SubscriptionException implements Exception {
  const SubscriptionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Загружает подписку по URL и разбирает её содержимое.
Future<ImportResult> fetchSubscription(
  String url, {
  required http.Client client,
  required String Function() newId,
}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !(uri.isScheme('https') || uri.isScheme('http')) || uri.host.isEmpty) {
    throw SubscriptionException('bad url: $url');
  }
  final http.Response response;
  try {
    response = await client
        .get(uri, headers: {'User-Agent': 'vpnclient/0.1'})
        .timeout(const Duration(seconds: 20));
  } on Exception catch (e) {
    throw SubscriptionException(e.toString());
  }
  if (response.statusCode != 200) {
    throw SubscriptionException('HTTP ${response.statusCode}');
  }
  return parseLinks(utf8.decode(response.bodyBytes, allowMalformed: true), newId: newId);
}
