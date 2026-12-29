import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/storage/local_message_repository.dart';
import 'package:meowgram_client/src/storage/thumbnail_cache.dart';

/// Who the cached data belongs to: one account on one server.
class AccountScope {
  final String server;
  final String issuer;
  final String sub;

  const AccountScope({
    required this.server,
    required this.issuer,
    required this.sub,
  });

  /// The signed-in account on the configured server.
  AccountScope.current(this.sub)
      : server = AppConfig.apiBaseUrl,
        issuer = AppConfig.autheliaIssuerUrl;

  /// Opaque, so box names and stored cursors carry no address or subject.
  String get id => sha256
      .convert(utf8.encode(jsonEncode([server, issuer, sub])))
      .toString()
      .substring(0, 32);
}

/// Everything this device keeps for one [AccountScope]: messages and cursors
/// per conversation, the last known conversation list, and unsent drafts.
///
/// Must only be used from the UI isolate (Hive is not multi-isolate safe).
class AccountStore {
  /// Most messages kept on the device across all conversations.
  static const int maxCachedMessages = 10000;

  /// Small pictures of shared photos and videos.
  final ThumbnailCache thumbnails;

  final Future<Map<String, Object?> Function()> _read;
  final Future<void> Function(Map<String, Object?> puts, List<String> deletes)
      _write;

  AccountStore._(this._read, this._write, this.thumbnails);

  /// Keeps everything in memory (tests, or when storage is unavailable).
  factory AccountStore.memory() {
    final data = <String, Object?>{};
    return AccountStore._(
      Future.value(() => data),
      (puts, deletes) async {
        deletes.forEach(data.remove);
        data.addAll(puts);
      },
      ThumbnailCache.memory(),
    );
  }

  /// Backed by a Hive box, or by memory if [opening] fails. Once the box is
  /// closed (sign-out), late reads see nothing and late writes fail.
  factory AccountStore.hive(
    Future<Box<Object?>> opening, {
    ThumbnailCache? thumbnails,
  }) {
    final fallback = AccountStore.memory();
    final box = opening.then<Box<Object?>?>((b) => b, onError: (Object e) {
      debugPrint('Notice: local storage unavailable: $e');
      return null;
    });
    return AccountStore._(
      box.then((b) => b == null
          ? fallback._read.then((read) => read)
          : () => b.isOpen
              ? b.toMap().cast<String, Object?>()
              : const <String, Object?>{}),
      (puts, deletes) async {
        final b = await box;
        if (b == null) return fallback._write(puts, deletes);
        if (!b.isOpen) throw StateError('Local storage is closed');
        await b.deleteAll(deletes);
        await b.putAll(puts);
      },
      thumbnails ?? ThumbnailCache.memory(),
    );
  }

  static String _conversationKey(String? channelId) => channelId ?? 'lounge';
  static String _messagePrefix(String? c) => 'm:${_conversationKey(c)}:';
  static String _cursorKey(String? c) => 'c:${_conversationKey(c)}';
  static String _draftKey(String? c) => 'd:${_conversationKey(c)}';
  static const String _lightPrefix = 'l:';
  static const String _listKey = 'conversations';

  LocalMessageRepository messages(String? channelId) =>
      _ConversationMessages(this, channelId);

  /// The conversation list as last seen, for the first frame and offline use.
  Future<List<Conversation>> conversations() async {
    final raw = (await _read)()[_listKey];
    if (raw is! String) return const [];
    return [
      for (final c in jsonDecode(raw) as List) Conversation.fromJson(c as Map),
    ];
  }

  Future<void> saveConversations(List<Conversation> list) =>
      _write({_listKey: jsonEncode([for (final c in list) c.toJson()])}, []);

  Future<String> draft(String? channelId) async =>
      (await _read)()[_draftKey(channelId)] as String? ?? '';

  Future<void> saveDraft(String? channelId, String text) => text.isEmpty
      ? _write({}, [_draftKey(channelId)])
      : _write({_draftKey(channelId): text}, []);

  /// The newest cached message of every conversation; key null is the lounge.
  Future<Map<String?, ChatMessage>> latestMessages() async {
    final newest = <String, (DateTime, Map<dynamic, dynamic>)>{};
    for (final MapEntry(:key, :value) in (await _read)().entries) {
      if (!key.startsWith('m:') || value is! Map) continue;
      final at = DateTime.tryParse(value['created_at']?.toString() ?? '');
      if (at == null) continue;
      final conversation = key.split(':')[1];
      final known = newest[conversation];
      if (known == null || at.isAfter(known.$1)) {
        newest[conversation] = (at, value);
      }
    }
    return {
      for (final MapEntry(:key, :value) in newest.entries)
        (key == 'lounge' ? null : key):
            ChatMessage.fromJson(Map<String, dynamic>.from(value.$2)),
    };
  }

  /// The chosen light per conversation, by name; key null is the lounge.
  Future<Map<String?, String>> lights() async => {
        for (final MapEntry(:key, :value) in (await _read)().entries)
          if (key.startsWith(_lightPrefix) && value is String)
            (key == '${_lightPrefix}lounge'
                ? null
                : key.substring(_lightPrefix.length)): value,
      };

  Future<void> saveLight(String? channelId, String name) =>
      _write({'$_lightPrefix${_conversationKey(channelId)}': name}, const []);

  /// Conversations with anything cached, including ones no longer listed.
  Future<Set<String>> cachedGroups() async => {
        for (final key in (await _read)().keys)
          if (key.startsWith('c:') || key.startsWith('m:'))
            key.split(':')[1],
      }..remove('lounge');

  /// Deletes a group's messages, thumbnails, cursor and light. The unsent draft
  /// stays until [saveDraft] clears it.
  Future<void> dropGroup(String channelId) async {
    await thumbnails.dropGroup(channelId);
    final prefix = _messagePrefix(channelId);
    await _write({}, [
      _cursorKey(channelId),
      '$_lightPrefix${_conversationKey(channelId)}',
      ...(await _read)().keys.where((k) => k.startsWith(prefix)),
    ]);
  }
}

class _ConversationMessages implements LocalMessageRepository {
  final AccountStore _store;
  final String? _channelId;

  _ConversationMessages(this._store, this._channelId);

  static List<MapEntry<String, ChatMessage>> _decode(
    Map<String, Object?> data,
    String prefix,
  ) =>
      [
        for (final entry in data.entries)
          if (entry.key.startsWith(prefix))
            MapEntry(
              entry.key,
              ChatMessage.fromJson(Map<String, dynamic>.from(entry.value as Map)),
            ),
      ]..sort((a, b) => ChatMessage.compare(a.value, b.value));

  @override
  Future<List<ChatMessage>> getCachedMessages() async {
    final read = await _store._read;
    return [
      for (final e in _decode(read(), AccountStore._messagePrefix(_channelId)))
        e.value,
    ];
  }

  Map<String, Object?> _entries(List<ChatMessage> messages) => {
        for (final m in messages)
          if (LocalMessageRepository.isCacheable(m) && m.channelId == _channelId)
            '${AccountStore._messagePrefix(_channelId)}${m.id}': m.toJson(),
      };

  @override
  Future<void> saveMessages(List<ChatMessage> messages) async {
    final entries = _entries(messages);
    if (entries.isEmpty) return;
    try {
      await _store._write(entries, const []);
      await _prune();
    } catch (e) {
      debugPrint('Warning: Failed to cache messages: $e');
    }
  }

  @override
  Future<SyncCursor?> getCursor() async =>
      SyncCursor.fromJson((await _store._read)()[
          AccountStore._cursorKey(_channelId)]);

  @override
  Future<void> savePage(List<ChatMessage> messages, SyncCursor cursor) async {
    await _store._write(_entries(messages), const []);
    final current = await getCursor();
    if (current == null || cursor.isAfter(current)) {
      await _store._write(
        {AccountStore._cursorKey(_channelId): cursor.toJson()},
        const [],
      );
    }
    await _prune();
  }

  /// Drops the oldest messages once a limit is passed by 10%, so the full
  /// decode is rare. Cursors stay: dropped messages are not fetched again.
  Future<void> _prune() async {
    if ((await _store._read)().length <=
        LocalMessageRepository.maxCachedMessages) {
      return;
    }
    for (final (prefix, max) in [
      (
        AccountStore._messagePrefix(_channelId),
        LocalMessageRepository.maxCachedMessages,
      ),
      ('m:', AccountStore.maxCachedMessages),
    ]) {
      final data = (await _store._read)();
      final count = data.keys.where((k) => k.startsWith(prefix)).length;
      if (count <= max + max ~/ 10) continue;
      await _store._write(const {}, [
        for (final e in _decode(data, prefix).take(count - max)) e.key,
      ]);
    }
  }
}

/// Opens and clears the [AccountStore]s on this device.
class AccountStores {
  static const String _registryBox = 'meowgram_accounts_v2';
  static const String _legacyKey = 'legacy_cache';
  static const String _thumbnails = '_thumbnails';

  /// The single lounge cache of 2.0.0 and older. It does not say whose it is.
  static const String legacyBox = 'meowgram_messages_v1';

  /// Returns at once; reads wait for the box. [ownsLegacyCache] says that an
  /// older version's cache is known to belong to this account
  /// (`AuthController.sessionRestored`). Otherwise it is left untouched and
  /// never shown, and the lounge is fetched again.
  static AccountStore open(AccountScope scope, {bool ownsLegacyCache = false}) =>
      AccountStore.hive(
        _open(scope, ownsLegacyCache),
        thumbnails: ThumbnailCache(() => _openThumbnails(scope)),
      );

  static Future<LazyBox<Object?>> _openThumbnails(AccountScope scope) async {
    final registry = await Hive.openBox<Object?>(_registryBox);
    final name = 'meowgram_v2_${scope.id}$_thumbnails';
    await registry.put('box:$name', true);
    return Hive.openLazyBox<Object?>(name);
  }

  static Future<Box<Object?>> _open(AccountScope scope, bool ownsLegacy) async {
    final registry = await Hive.openBox<Object?>(_registryBox);
    final name = 'meowgram_v2_${scope.id}';
    // Registered first, so sign-out finds the box even after a crash here.
    await registry.put('box:$name', true);
    final box = await Hive.openBox<Object?>(name);
    if (registry.get(_legacyKey) == null) {
      final import = ownsLegacy && await Hive.boxExists(legacyBox);
      if (import) await _importLegacy(box);
      // Recorded last: an interrupted import runs again and overwrites the same
      // keys.
      await registry.put(_legacyKey, import ? 'imported' : 'quarantined');
    }
    return box;
  }

  static Future<void> _importLegacy(Box<Object?> box) async {
    final legacy = await Hive.openBox<Map<dynamic, dynamic>>(legacyBox);
    final lounge = _ConversationMessages(
      AccountStore.hive(Future.value(box)),
      null,
    );
    final messages = [
      for (final raw in legacy.values)
        ChatMessage.fromJson(Map<String, dynamic>.from(raw)),
    ]
        .where((m) => LocalMessageRepository.isCacheable(m) && m.channelId == null)
        .toList()
      ..sort(ChatMessage.compare);
    if (messages.isEmpty) return;
    // The old app also caught up from its newest message.
    await lounge.savePage(messages, SyncCursor.of(messages.last));
  }

  /// Sign-out: deletes every account's data on this device. An old cache is
  /// deleted too if it was imported; one of unknown origin stays untouched.
  static Future<void> clearAll() async {
    final registry = await Hive.openBox<Object?>(_registryBox);
    for (final key in registry.keys.cast<String>().toList()) {
      if (!key.startsWith('box:')) continue;
      final name = key.substring(4);
      // deleteFromDisk on an open box closes it, which stops late writes.
      final BoxBase<Object?> box = name.endsWith(_thumbnails)
          ? await Hive.openLazyBox<Object?>(name)
          : await Hive.openBox<Object?>(name);
      await box.clear();
      await box.deleteFromDisk();
      await registry.delete(key);
    }
    if (registry.get(_legacyKey) == 'imported') {
      final legacy = await Hive.openBox<Map<dynamic, dynamic>>(legacyBox);
      await legacy.clear();
    }
  }
}
