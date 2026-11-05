import '../gen/vpn/v1/daemon.pb.dart';

/// Сервер в списке пользователя. Конфигурация хранится в виде proto-профиля,
/// который без преобразований уходит демону.
class ServerEntry {
  const ServerEntry({required this.profile, this.subscriptionId});

  final Profile profile;

  /// Подписка, из которой пришёл сервер. При обновлении подписки
  /// её серверы заменяются целиком.
  final String? subscriptionId;

  String get id => profile.id;
  String get name => profile.name;

  String get protocolLabel => switch (profile.whichProtocol()) {
        Profile_Protocol.vless => 'VLESS',
        Profile_Protocol.hysteria2 => 'Hysteria2',
        Profile_Protocol.notSet => '?',
      };

  String get address {
    final host = profile.server.contains(':') ? '[${profile.server}]' : profile.server;
    return '$host:${profile.port}';
  }

  ServerEntry copyWith({Profile? profile}) =>
      ServerEntry(profile: profile ?? this.profile, subscriptionId: subscriptionId);

  Map<String, Object?> toJson() => {
        'profile': profile.toProto3Json(),
        if (subscriptionId != null) 'subscriptionId': subscriptionId,
      };

  factory ServerEntry.fromJson(Map<String, Object?> json) => ServerEntry(
        profile: Profile()..mergeFromProto3Json(json['profile'], ignoreUnknownFields: true),
        subscriptionId: json['subscriptionId'] as String?,
      );
}

class Subscription {
  const Subscription({required this.id, required this.name, required this.url, this.updatedAt});

  final String id;
  final String name;
  final String url;
  final DateTime? updatedAt;

  Subscription copyWith({String? name, String? url, DateTime? updatedAt}) => Subscription(
        id: id,
        name: name ?? this.name,
        url: url ?? this.url,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
      };

  factory Subscription.fromJson(Map<String, Object?> json) => Subscription(
        id: json['id'] as String,
        name: json['name'] as String,
        url: json['url'] as String,
        updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? ''),
      );
}
