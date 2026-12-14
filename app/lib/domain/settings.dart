import '../gen/vpn/v1/daemon.pb.dart' as pb;

enum RoutingMode { full, bypass }

class AppSettings {
  const AppSettings({
    this.routingMode = RoutingMode.full,
    this.bypassDomains = const [],
    this.dnsServer = '',
    this.killSwitch = true,
    this.autoReconnect = true,
    this.autoConnect = false,
    this.launchAtLogin = false,
    this.ipv6 = false,
    this.externalIpUrl = defaultExternalIpUrl,
    this.selectedServerId,
  });

  static const defaultExternalIpUrl = 'https://api.ipify.org';
  static const defaultDnsServer = 'https://1.1.1.1/dns-query';

  final RoutingMode routingMode;
  final List<String> bypassDomains;

  /// Пусто — DNS по умолчанию демона.
  final String dnsServer;
  final bool killSwitch;
  final bool autoReconnect;
  final bool autoConnect;
  final bool launchAtLogin;
  final bool ipv6;
  final String externalIpUrl;
  final String? selectedServerId;

  pb.ConnectionSettings toConnectionSettings({bool killSwitchSupported = true}) => pb.ConnectionSettings(
        routingMode: routingMode == RoutingMode.bypass
            ? pb.RoutingMode.ROUTING_MODE_BYPASS_LIST
            : pb.RoutingMode.ROUTING_MODE_FULL,
        bypassDomains: routingMode == RoutingMode.bypass ? bypassDomains : const <String>[],
        dnsServer: dnsServer,
        killSwitch: killSwitchSupported && killSwitch,
        autoReconnect: autoReconnect,
        ipv6: ipv6,
      );

  AppSettings copyWith({
    RoutingMode? routingMode,
    List<String>? bypassDomains,
    String? dnsServer,
    bool? killSwitch,
    bool? autoReconnect,
    bool? autoConnect,
    bool? launchAtLogin,
    bool? ipv6,
    String? externalIpUrl,
    String? Function()? selectedServerId,
  }) =>
      AppSettings(
        routingMode: routingMode ?? this.routingMode,
        bypassDomains: bypassDomains ?? this.bypassDomains,
        dnsServer: dnsServer ?? this.dnsServer,
        killSwitch: killSwitch ?? this.killSwitch,
        autoReconnect: autoReconnect ?? this.autoReconnect,
        autoConnect: autoConnect ?? this.autoConnect,
        launchAtLogin: launchAtLogin ?? this.launchAtLogin,
        ipv6: ipv6 ?? this.ipv6,
        externalIpUrl: externalIpUrl ?? this.externalIpUrl,
        selectedServerId: selectedServerId != null ? selectedServerId() : this.selectedServerId,
      );

  Map<String, Object?> toJson() => {
        'routingMode': routingMode.name,
        'bypassDomains': bypassDomains,
        'dnsServer': dnsServer,
        'killSwitch': killSwitch,
        'autoReconnect': autoReconnect,
        'autoConnect': autoConnect,
        'launchAtLogin': launchAtLogin,
        'ipv6': ipv6,
        'externalIpUrl': externalIpUrl,
        'selectedServerId': selectedServerId,
      };

  /// Неизвестные и битые поля заменяются значениями по умолчанию,
  /// чтобы испорченный файл настроек не ломал запуск.
  factory AppSettings.fromJson(Map<String, Object?> json) {
    const d = AppSettings();
    T read<T>(String key, T fallback) {
      final v = json[key];
      return v is T ? v : fallback;
    }

    return AppSettings(
      routingMode: RoutingMode.values.asNameMap()[json['routingMode']] ?? d.routingMode,
      bypassDomains: (json['bypassDomains'] as List?)?.whereType<String>().toList() ?? d.bypassDomains,
      dnsServer: read('dnsServer', d.dnsServer),
      killSwitch: read('killSwitch', d.killSwitch),
      autoReconnect: read('autoReconnect', d.autoReconnect),
      autoConnect: read('autoConnect', d.autoConnect),
      launchAtLogin: read('launchAtLogin', d.launchAtLogin),
      ipv6: read('ipv6', d.ipv6),
      externalIpUrl: read('externalIpUrl', d.externalIpUrl),
      selectedServerId: json['selectedServerId'] as String?,
    );
  }
}
