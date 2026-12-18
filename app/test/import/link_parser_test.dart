import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vpnclient/gen/vpn/v1/daemon.pb.dart';
import 'package:vpnclient/import/importer.dart';
import 'package:vpnclient/import/link_parser.dart';

const uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';

Profile parse(String link) => parseLink(link, id: 'id1');

void expectError(String link, LinkErrorKind kind) {
  expect(
    () => parse(link),
    throwsA(isA<LinkParseException>().having((e) => e.kind, 'kind', kind)),
    reason: link,
  );
}

void main() {
  group('VLESS', () {
    test('Reality + Vision (формат 3x-ui)', () {
      final p = parse('vless://$uuid@203.0.113.10:443?type=tcp&security=reality'
          '&pbk=jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0&fp=chrome&sni=www.microsoft.com'
          '&sid=0123abcd&spx=%2F&flow=xtls-rprx-vision#%D0%93%D0%B5%D1%80%D0%BC%D0%B0%D0%BD%D0%B8%D1%8F');
      expect(p.id, 'id1');
      expect(p.name, 'Германия');
      expect(p.server, '203.0.113.10');
      expect(p.port, 443);
      expect(p.vless.uuid, uuid);
      expect(p.vless.flow, 'xtls-rprx-vision');
      expect(p.vless.tls.serverName, 'www.microsoft.com');
      expect(p.vless.tls.utlsFingerprint, 'chrome');
      expect(p.vless.tls.reality.publicKey, 'jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0');
      expect(p.vless.tls.reality.shortId, '0123abcd');
      expect(p.vless.hasTransport(), isFalse);
    });

    test('TLS + WebSocket с early data в пути', () {
      final p = parse('vless://$uuid@cdn.example.com:443?encryption=none&security=tls'
          '&sni=cdn.example.com&alpn=h2%2Chttp%2F1.1&type=ws&host=cdn.example.com'
          '&path=%2Fws%3Fed%3D2048#ws');
      expect(p.vless.tls.alpn, ['h2', 'http/1.1']);
      expect(p.vless.tls.hasReality(), isFalse);
      final ws = p.vless.transport.ws;
      expect(ws.path, '/ws');
      expect(ws.host, 'cdn.example.com');
      expect(ws.maxEarlyData, 2048);
      expect(ws.earlyDataHeaderName, 'Sec-WebSocket-Protocol');
    });

    test('gRPC, httpupgrade и h2', () {
      expect(parse('vless://$uuid@a.com:443?security=tls&type=grpc&serviceName=svc').vless.transport.grpc.serviceName,
          'svc');
      final up = parse('vless://$uuid@a.com:80?type=httpupgrade&path=%2Fup&host=b.com').vless.transport.httpUpgrade;
      expect([up.path, up.host], ['/up', 'b.com']);
      final h2 = parse('vless://$uuid@a.com:443?security=tls&type=h2&path=%2Fh&host=x.com,y.com').vless.transport.http;
      expect(h2.host, ['x.com', 'y.com']);
    });

    test('плюс в значении не превращается в пробел', () {
      final p = parse('vless://$uuid@a.com:443?type=ws&path=%2Fa+b');
      expect(p.vless.transport.ws.path, '/a+b');
    });

    test('IPv6 и имя по умолчанию', () {
      final p = parse('vless://$uuid@[2001:db8::1]:8443?security=tls&allowInsecure=1');
      expect(p.server, '2001:db8::1');
      expect(p.name, '[2001:db8::1]:8443');
      expect(p.vless.tls.insecure, isTrue);
    });

    test('импорт VLESS/XHTTP сохраняет host, path и режим', () {
      final profile = parseLink(
        'vless://$uuid@a.com:443?security=tls&type=xhttp&host=front.example&path=%2Ftransport&mode=stream-up',
        id: 'xhttp',
      );
      final xhttp = profile.vless.transport.xhttp;
      expect(xhttp.host, 'front.example');
      expect(xhttp.path, '/transport');
      expect(xhttp.mode, 'stream-up');
    });

    test('неподдерживаемое и некорректное', () {
      expectError('vless://$uuid@a.com:443?type=xhttp&mode=invalid', LinkErrorKind.invalidValue);
      expectError('vless://$uuid@a.com:443?type=xhttp&flow=xtls-rprx-vision', LinkErrorKind.unsupportedSecurity);
      expectError('vless://$uuid@a.com:443?type=kcp', LinkErrorKind.unsupportedTransport);
      expectError('vless://$uuid@a.com:443?headerType=http', LinkErrorKind.unsupportedTransport);
      expectError('vless://$uuid@a.com:443?security=xtls', LinkErrorKind.unsupportedSecurity);
      expectError('vless://$uuid@a.com:443?encryption=mlkem768x25519plus', LinkErrorKind.unsupportedSecurity);
      expectError('vless://$uuid@a.com:443?security=reality', LinkErrorKind.missingField);
      expectError('vless://not-a-uuid@a.com:443', LinkErrorKind.invalidValue);
      expectError('vless://$uuid@a.com:99999', LinkErrorKind.invalidValue);
      expectError('vless://$uuid@a.com', LinkErrorKind.missingField);
      expectError('vless://$uuid@a.com:443?fp=netscape&security=tls', LinkErrorKind.invalidValue);
      expectError('vmess://eyJhZGQiOiIxIn0=', LinkErrorKind.unsupportedScheme);
      expectError('garbage', LinkErrorKind.malformed);
    });
  });

  group('Hysteria2', () {
    test('полная ссылка', () {
      final p = parse('hysteria2://p%40ss:word@hy.example.com:443/?sni=real.example.com&insecure=1'
          '&obfs=salamander&obfs-password=obfs&up=50&down=200%20mbps#hy');
      expect(p.whichProtocol(), Profile_Protocol.hysteria2);
      expect(p.hysteria2.password, 'p@ss:word');
      expect(p.port, 443);
      expect(p.hysteria2.tls.serverName, 'real.example.com');
      expect(p.hysteria2.tls.insecure, isTrue);
      expect(p.hysteria2.obfsType, 'salamander');
      expect(p.hysteria2.obfsPassword, 'obfs');
      expect(p.hysteria2.upMbps, 50);
      expect(p.hysteria2.downMbps, 200);
      expect(p.hysteria2.serverPorts, isEmpty);
    });

    test('port hopping', () {
      final multi = parse('hy2://secret@1.2.3.4:443,20000-30000');
      expect(multi.port, 443);
      expect(multi.hysteria2.serverPorts, ['443:443', '20000:30000']);
      final mport = parse('hy2://secret@1.2.3.4:443?mport=5000-6000');
      expect(mport.hysteria2.serverPorts, ['5000:6000']);
      final range = parse('hy2://secret@1.2.3.4:20000-30000/');
      expect(range.port, 20000);
    });

    test('ошибки', () {
      expectError('hy2://@a.com:443', LinkErrorKind.missingField);
      expectError('hy2://x@a.com:443?obfs=gecko', LinkErrorKind.unsupportedSecurity);
      expectError('hy2://x@a.com:443?obfs=salamander', LinkErrorKind.missingField);
      expectError('hy2://x@a.com:300-200', LinkErrorKind.invalidValue);
    });
  });

  group('импорт списка', () {
    var n = 0;
    String newId() => 'id${n++}';
    const links = 'vless://$uuid@a.com:443#one\n'
        '\n'
        '# комментарий\n'
        'hy2://pw@b.com:443#two\n'
        'trojan://pw@c.com:443\n';

    test('текст со ссылками', () {
      final r = parseLinks(links, newId: newId);
      expect(r.profiles.map((p) => p.name), ['one', 'two']);
      expect(r.errors.single.line, 5);
      expect(r.errors.single.error.kind, LinkErrorKind.unsupportedScheme);
    });

    test('подписка в base64 и base64url без паддинга', () {
      final b64 = base64.encode(utf8.encode(links));
      expect(parseLinks(b64, newId: newId).profiles, hasLength(2));
      final url = base64Url.encode(utf8.encode(links)).replaceAll('=', '');
      expect(parseLinks('$url\n', newId: newId).profiles, hasLength(2));
    });

    test('загрузка подписки', () async {
      final client = MockClient((req) async {
        expect(req.url.toString(), 'https://sub.example.com/abc');
        return http.Response(base64.encode(utf8.encode(links)), 200);
      });
      final r = await fetchSubscription('https://sub.example.com/abc', client: client, newId: newId);
      expect(r.profiles, hasLength(2));

      final failing = MockClient((_) async => http.Response('nope', 403));
      expect(fetchSubscription('https://sub.example.com/abc', client: failing, newId: newId),
          throwsA(isA<SubscriptionException>()));
      expect(fetchSubscription('file:///etc/passwd', client: failing, newId: newId),
          throwsA(isA<SubscriptionException>()));
    });
  });
}
