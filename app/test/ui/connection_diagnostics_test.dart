import 'package:flutter_test/flutter_test.dart';
import 'package:vpnclient/core/vpn_backend.dart';
import 'package:vpnclient/core/diagnostic_report.dart';

void main() {
  test('copied diagnostics omit raw errors and profile metadata', () {
    const state = VpnState(
      phase: VpnPhase.disconnected,
      profileId: 'private-profile-id',
      error: VpnError(
        VpnErrorCode.dnsResolve,
        'lookup secret-host.example failed',
        dns: DnsDiagnostic(
          beforeTunnel: true,
          interfaces: [
            DnsInterface('private-adapter-name', [
              '192.0.2.53',
              'https://example.test/secret-token',
            ], wireGuard: true),
          ],
        ),
      ),
    );
    final report = buildDiagnosticReport(state, 'linux');
    expect(report, contains('DNS before tunnel'));
    expect(report, contains('Interface 1 (WireGuard): 192.0.2.53'));
    for (final secret in [
      'private-profile-id',
      'secret-host',
      'private-adapter-name',
      'secret-token',
    ]) {
      expect(report, isNot(contains(secret)));
    }
  });
}
