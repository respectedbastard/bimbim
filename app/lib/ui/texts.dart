import 'dart:io';

import 'package:flutter/widgets.dart';

import '../core/vpn_backend.dart';
import '../import/link_parser.dart';
import '../l10n/app_localizations.dart';
import '../state/providers.dart';

extension L10nContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}

extension VpnTexts on AppLocalizations {
  String phase(VpnPhase phase) => switch (phase) {
        VpnPhase.daemonUnavailable => phaseDaemonUnavailable,
        VpnPhase.accessDenied => phaseAccessDenied,
        VpnPhase.disconnected => phaseDisconnected,
        VpnPhase.connecting => phaseConnecting,
        VpnPhase.connected => phaseConnected,
        VpnPhase.reconnecting => phaseReconnecting,
        VpnPhase.disconnecting => phaseDisconnecting,
      };

  String vpnError(VpnErrorCode code) => switch (code) {
        VpnErrorCode.invalidProfile => errorInvalidProfile,
        VpnErrorCode.dnsResolve => errorDnsResolve,
        VpnErrorCode.serverUnreachable => errorServerUnreachable,
        VpnErrorCode.handshake => errorHandshake,
        VpnErrorCode.tun => errorTun,
        VpnErrorCode.healthCheck => errorHealthCheck,
        VpnErrorCode.internal => errorInternal,
      };

  String linkError(LinkParseException e) => switch (e.kind) {
        LinkErrorKind.unsupportedScheme => linkErrorUnsupportedScheme(e.detail),
        LinkErrorKind.malformed => linkErrorMalformed,
        LinkErrorKind.missingField => linkErrorMissingField(e.detail),
        LinkErrorKind.unsupportedTransport => linkErrorUnsupportedTransport(e.detail),
        LinkErrorKind.unsupportedSecurity => linkErrorUnsupportedSecurity(e.detail),
        LinkErrorKind.invalidValue => linkErrorInvalidValue(e.detail),
      };

  /// Текст для ошибки команды подключения/отключения.
  String commandError(Object e) => switch (e) {
        NoServerException() => errorNoServer,
        BackendException(unavailable: true) => errorDaemonUnavailable,
        BackendException(denied: true) => Platform.isWindows ? windowsAccessDeniedHint : accessDeniedHint,
        BackendException(invalidProfile: true) => errorInvalidProfile,
        _ => errorCommand(e.toString()),
      };
}
