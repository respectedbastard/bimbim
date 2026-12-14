import 'dart:io';

import 'package:http/http.dart' as http;

abstract interface class AppAutostart {
  Future<void> set(bool enabled);
}

/// Автозапуск при входе в систему через ~/.config/autostart (XDG).
class Autostart implements AppAutostart {
  Autostart({String? home, String? executable})
      : _home = home ?? Platform.environment['HOME'] ?? '',
        _executable = executable ?? Platform.resolvedExecutable;

  static const fileName = 'vpnclient.desktop';
  static const minimizedArg = '--minimized';

  final String _home;
  final String _executable;

  File get file {
    final configHome = Platform.environment['XDG_CONFIG_HOME'];
    final base = configHome != null && configHome.isNotEmpty ? configHome : '$_home/.config';
    return File('$base/autostart/$fileName');
  }

  @override
  Future<void> set(bool enabled) async {
    if (!enabled) {
      if (await file.exists()) await file.delete();
      return;
    }
    await file.parent.create(recursive: true);
    await file.writeAsString('''
[Desktop Entry]
Type=Application
Name=VPN Client
Exec="${_executable.replaceAll('"', r'\"')}" $minimizedArg
Icon=vpnclient
X-GNOME-Autostart-enabled=true
NoDisplay=true
''');
  }
}

/// Определяет внешний IP запросом к настраиваемому сервису.
/// Сервис должен вернуть адрес простым текстом (как api.ipify.org).
Future<String> fetchExternalIp(http.Client client, String url) async {
  final response = await client.get(Uri.parse(url)).timeout(const Duration(seconds: 10));
  if (response.statusCode != 200) {
    throw HttpException('HTTP ${response.statusCode}', uri: Uri.parse(url));
  }
  final ip = response.body.trim();
  if (InternetAddress.tryParse(ip) == null) {
    throw FormatException('not an IP address', ip.length > 64 ? ip.substring(0, 64) : ip);
  }
  return ip;
}
