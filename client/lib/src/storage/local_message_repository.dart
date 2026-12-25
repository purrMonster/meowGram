import 'package:meowgram_client/src/models/chat_message.dart';

/// A position in a conversation: server time plus message id.
class SyncCursor {
  final DateTime createdAt;
  final String id;

  const SyncCursor(this.createdAt, this.id);

  SyncCursor.of(ChatMessage message)
      : createdAt = message.createdAt,
        id = message.id ?? '';

  bool isAfter(SyncCursor other) {
    final byTime = createdAt.compareTo(other.createdAt);
    return byTime != 0 ? byTime > 0 : id.compareTo(other.id) > 0;
  }

  Map<String, String> toJson() =>
      {'created_at': createdAt.toUtc().toIso8601String(), 'id': id};

  static SyncCursor? fromJson(Object? json) {
    if (json is! Map) return null;
    final at = DateTime.tryParse(json['created_at']?.toString() ?? '');
    return at == null ? null : SyncCursor(at, json['id']?.toString() ?? '');
  }
}

/// One conversation's cached messages and how far catch-up has completed.
///
/// Only server-confirmed chat messages (a PostgreSQL `id` and type `chat` or
/// `history`) are cached. Join/leave notices, error frames and presence are
/// transient and never stored.
abstract class LocalMessageRepository {
  /// Most messages kept on the device for one conversation.
  static const int maxCachedMessages = 2000;

  /// Whether a message belongs in the persistent cache.
  static bool isCacheable(ChatMessage m) =>
      m.id != null &&
      m.id!.isNotEmpty &&
      (m.type == 'chat' || m.type == 'history');

  /// Oldest first.
  Future<List<ChatMessage>> getCachedMessages();

  /// Best effort: a live message that isn't stored is fetched by catch-up.
  Future<void> saveMessages(List<ChatMessage> messages);

  /// Everything up to here was fetched and stored. Live and history messages
  /// never move it, because older ones may still be missing.
  Future<SyncCursor?> getCursor();

  /// Stores a fetched page, then moves the cursor. Throws if storage fails, so
  /// the page is fetched again.
  Future<void> savePage(List<ChatMessage> messages, SyncCursor cursor);
}
