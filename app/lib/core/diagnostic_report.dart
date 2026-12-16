import 'dart:io';

import 'vpn_backend.dart';

/// Copied diagnostics use typed fields only. Profile IDs, names, error messages,
/// adapter names, and raw log lines are not included.
String buildDiagnosticReport(VpnState state, String platform) {
  final error = state.error;
  final dns = error?.dns;
  return [
    'VPN Client',
    'OS: $platform',
    'State: ${state.phase.name}',
    if (error != null) 'Error: ${error.code.name}',
    'Kill switch: ${state.killSwitchActive ? 'on' : 'off'}',
    if (dns != null) ...[
      'Stage: ${dns.beforeTunnel ? 'DNS before tunnel' : 'DNS during connection'}',
      'Configured DNS:',
      for (final (index, link) in dns.interfaces.indexed)
        'Interface ${index + 1}${link.wireGuard ? ' (WireGuard)' : ''}: '
            '${link.servers.where((server) => InternetAddress.tryParse(server) != null).join(', ')}',
      if (dns.interfaces.isEmpty) 'Unavailable',
    ],
  ].join('\n');
}
