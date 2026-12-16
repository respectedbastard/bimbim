import '../gen/vpn/v1/daemon.pb.dart' as pb;

enum VpnPhase {
  /// Нет связи со службой.
  daemonUnavailable,

  /// Служба отказала в доступе (polkit): например, приложение запущено
  /// не из активного локального сеанса.
  accessDenied,
  disconnected,
  connecting,
  connected,
  reconnecting,
  disconnecting;

  /// Пользователь хочет быть в VPN.
  bool get isActive => this == connecting || this == connected || this == reconnecting;
}

enum VpnErrorCode { invalidProfile, dnsResolve, serverUnreachable, handshake, tun, healthCheck, internal }

class DnsInterface {
  const DnsInterface(this.name, this.servers, {this.wireGuard = false});

  final String name;
  final List<String> servers;
  final bool wireGuard;
}

class DnsDiagnostic {
  const DnsDiagnostic({required this.beforeTunnel, required this.interfaces});

  final bool beforeTunnel;
  final List<DnsInterface> interfaces;
}

class VpnError {
  const VpnError(this.code, this.message, {this.dns});

  final VpnErrorCode code;

  /// Технический текст для журнала.
  final String message;
  final DnsDiagnostic? dns;

  factory VpnError.fromProto(pb.Error error) {
    final dns = error.dnsDiagnostic;
    return VpnError(
      VpnState._errorCode(error.code),
      error.message,
      dns: error.hasDnsDiagnostic()
          ? DnsDiagnostic(
              beforeTunnel: dns.beforeTunnel,
              interfaces: [
                for (final link in dns.interfaces)
                  DnsInterface(link.name, List.unmodifiable(link.servers), wireGuard: link.wireguard),
              ],
            )
          : null,
    );
  }
}

class VpnState {
  const VpnState({
    required this.phase,
    this.profileId = '',
    this.connectedSince,
    this.error,
    this.killSwitchActive = false,
    this.reconnectAttempt = 0,
  });

  static const unavailable = VpnState(phase: VpnPhase.daemonUnavailable);
  static const denied = VpnState(phase: VpnPhase.accessDenied);

  /// Демон доступен и принимает команды.
  bool get isReachable => phase != VpnPhase.daemonUnavailable && phase != VpnPhase.accessDenied;

  final VpnPhase phase;
  final String profileId;
  final DateTime? connectedSince;
  final VpnError? error;
  final bool killSwitchActive;
  final int reconnectAttempt;

  factory VpnState.fromProto(pb.Status s) => VpnState(
        phase: switch (s.state) {
          pb.State.STATE_CONNECTING => VpnPhase.connecting,
          pb.State.STATE_CONNECTED => VpnPhase.connected,
          pb.State.STATE_RECONNECTING => VpnPhase.reconnecting,
          pb.State.STATE_DISCONNECTING => VpnPhase.disconnecting,
          _ => VpnPhase.disconnected,
        },
        profileId: s.profileId,
        connectedSince: s.hasConnectedSince() ? s.connectedSince.toDateTime().toLocal() : null,
        error: s.hasLastError() ? VpnError.fromProto(s.lastError) : null,
        killSwitchActive: s.killSwitchActive,
        reconnectAttempt: s.reconnectAttempt,
      );

  static VpnErrorCode _errorCode(pb.ErrorCode c) => switch (c) {
        pb.ErrorCode.ERROR_CODE_INVALID_PROFILE => VpnErrorCode.invalidProfile,
        pb.ErrorCode.ERROR_CODE_DNS_RESOLVE => VpnErrorCode.dnsResolve,
        pb.ErrorCode.ERROR_CODE_SERVER_UNREACHABLE => VpnErrorCode.serverUnreachable,
        pb.ErrorCode.ERROR_CODE_HANDSHAKE => VpnErrorCode.handshake,
        pb.ErrorCode.ERROR_CODE_TUN => VpnErrorCode.tun,
        pb.ErrorCode.ERROR_CODE_HEALTH_CHECK => VpnErrorCode.healthCheck,
        _ => VpnErrorCode.internal,
      };
}

class LogLine {
  const LogLine(this.time, this.level, this.message);

  final DateTime time;
  final String level;
  final String message;
}

/// Ошибка команды: демон недоступен или отверг запрос.
class BackendException implements Exception {
  const BackendException(this.message, {this.invalidProfile = false, this.unavailable = false, this.denied = false});

  final String message;
  final bool invalidProfile;
  final bool unavailable;
  final bool denied;

  @override
  String toString() => message;
}

/// Платформенный слой VPN. На Linux — gRPC-клиент к демону vpnd;
/// на других ОС появятся свои реализации.
abstract interface class VpnBackend {
  /// Поток состояний. Никогда не завершается: при потере связи с демоном
  /// отдаёт [VpnState.unavailable] и переподключается.
  Stream<VpnState> watchState();

  /// Null marks a new snapshot or a cleared journal.
  Stream<LogLine?> watchLogs();

  Future<void> clearLogs();

  Future<({String daemon, String singBox})> versions();

  Future<void> connect(pb.Profile profile, pb.ConnectionSettings settings);

  Future<void> disconnect();

  Future<void> close();
}
