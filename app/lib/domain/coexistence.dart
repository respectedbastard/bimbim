import '../gen/vpn/v1/daemon.pb.dart' as pb;

List<String> _strings(Object? value) =>
    value is List ? value.whereType<String>().toList() : const [];

String _string(Object? value) => value is String ? value : '';

class CoexistenceSettings {
  const CoexistenceSettings({
    this.enabled = false,
    this.bootstrapDns = '',
    this.links = const [],
    this.endpoints = const [],
  });

  final bool enabled;
  final String bootstrapDns;
  final List<CoexistenceLink> links;
  final List<String> endpoints;

  pb.VPNCoexistence toProto() => pb.VPNCoexistence(
    enabled: enabled,
    bootstrapDns: bootstrapDns,
    links: links.map((link) => link.toProto()),
    endpoints: endpoints,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'bootstrapDns': bootstrapDns,
    'links': links.map((link) => link.toJson()).toList(),
    'endpoints': endpoints,
  };

  factory CoexistenceSettings.fromJson(Map<String, Object?> json) =>
      CoexistenceSettings(
        enabled: json['enabled'] == true,
        bootstrapDns: _string(json['bootstrapDns']),
        links: switch (json['links']) {
          final List links =>
            links
                .whereType<Map<String, Object?>>()
                .map(CoexistenceLink.fromJson)
                .toList(),
          _ => const [],
        },
        endpoints: _strings(json['endpoints']),
      );
}

class CoexistenceLink {
  const CoexistenceLink({
    required this.interfaceName,
    this.networks = const [],
    this.domains = const [],
    this.dns = '',
  });

  final String interfaceName;
  final List<String> networks;
  final List<String> domains;
  final String dns;

  pb.ExternalVPNLink toProto() => pb.ExternalVPNLink(
    interfaceName: interfaceName,
    networks: networks,
    domains: domains,
    dns: dns,
  );

  Map<String, Object?> toJson() => {
    'interfaceName': interfaceName,
    'networks': networks,
    'domains': domains,
    'dns': dns,
  };

  factory CoexistenceLink.fromJson(Map<String, Object?> json) =>
      CoexistenceLink(
        interfaceName: _string(json['interfaceName']),
        networks: _strings(json['networks']),
        domains: _strings(json['domains']),
        dns: _string(json['dns']),
      );
}
