import 'package:flutter/foundation.dart';

/// A human or bot, always addressed by kind and id together: a bot's id may
/// equal a person's.
@immutable
class Principal {
  final String kind;
  final String id;
  final String label;

  const Principal({required this.kind, required this.id, this.label = ''});

  bool get isBot => kind == 'bot';
  bool isSelf(String? sub) => kind == 'human' && id == sub;

  /// Name as shown in lists; bots are always marked.
  String get displayName {
    final name = label.isEmpty ? 'Unknown' : label;
    return isBot ? '$name · Bot' : name;
  }

  factory Principal.fromJson(Map<dynamic, dynamic> json) => Principal(
        kind: json['kind'] as String,
        id: json['id'] as String,
        label: json['display_label'] as String? ?? '',
      );

  /// The typed reference the server accepts in requests.
  Map<String, String> toRef() => {'kind': kind, 'id': id};

  Map<String, dynamic> toJson() => {...toRef(), 'display_label': label};

  @override
  bool operator ==(Object other) =>
      other is Principal && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);
}

/// One entry of the conversation list: the lounge ([channelId] null) or a group.
@immutable
class Conversation {
  static const String loungeTitle = 'general-lounge';

  final String? channelId;
  final String? name;
  final int memberCount;

  /// Up to ten members; [memberCount] is the full count.
  final List<Principal> members;
  final DateTime? lastActivityAt;
  final int unreadCount;
  final bool muted;

  const Conversation({
    this.channelId,
    this.name,
    this.memberCount = 0,
    this.members = const [],
    this.lastActivityAt,
    this.unreadCount = 0,
    this.muted = false,
  });

  bool get isLounge => channelId == null;

  /// The group's name, or the other members when it has none.
  String title(String? mySub) {
    if (isLounge) return loungeTitle;
    if (name != null && name!.isNotEmpty) return name!;
    final others = members.where((m) => !m.isSelf(mySub)).toList();
    if (others.isEmpty) return 'Just you';
    const shown = 3;
    final hidden =
        memberCount - members.length + others.length - shown;
    final labels = others.take(shown).map((m) => m.displayName).join(', ');
    return hidden > 0 ? '$labels +$hidden' : labels;
  }

  Conversation copyWith({int? unreadCount, bool? muted}) => Conversation(
        channelId: channelId,
        name: name,
        memberCount: memberCount,
        members: members,
        lastActivityAt: lastActivityAt,
        unreadCount: unreadCount ?? this.unreadCount,
        muted: muted ?? this.muted,
      );

  factory Conversation.fromJson(Map<dynamic, dynamic> json) {
    final summary = json['member_summary'] as Map? ?? const {};
    return Conversation(
      channelId: json['channel_id'] as String?,
      name: json['name'] as String?,
      memberCount: (summary['count'] as num?)?.toInt() ?? 0,
      members: [
        for (final m in summary['members'] as List? ?? const [])
          Principal.fromJson(m as Map),
      ],
      lastActivityAt: DateTime.tryParse(
        json['last_activity_at'] as String? ?? '',
      ),
      unreadCount: (json['unread_count'] as num?)?.toInt() ?? 0,
      muted: json['muted'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'channel_id': channelId,
        'name': name,
        'member_summary': {
          'count': memberCount,
          'members': [for (final m in members) m.toJson()],
        },
        'last_activity_at': lastActivityAt?.toUtc().toIso8601String(),
        'unread_count': unreadCount,
        'muted': muted,
      };
}
