import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/services/conversation_api.dart';
import 'package:meowgram_client/src/services/sync_service.dart';
import 'package:meowgram_client/src/storage/account_store.dart';
import 'package:meowgram_client/src/theme/cats.dart';

/// The conversation list, the selected conversation, and every change to them.
///
/// The server is the authority for membership, order, unread counts and mute.
/// This shows the stored list first, then re-reads it on start, on resume, after
/// each change and every [pollInterval] while the app is in the foreground.
class ConversationsController extends ChangeNotifier {
  static const Duration pollInterval = Duration(seconds: 30);

  final ConversationApi api;
  final AccountStore store;
  final String? Function() _token;
  final http.Client? _client;

  ConversationsController({
    required this.store,
    required String? Function() tokenProvider,
    http.Client? client,
  })  : _token = tokenProvider,
        _client = client,
        api = ConversationApi(tokenProvider: tokenProvider, client: client);

  List<Conversation> _list = const [Conversation()];

  /// The lounge first, then groups by latest activity.
  List<Conversation> get conversations => _list;

  Conversation _selected = const Conversation();
  Conversation get selected => _selected;

  bool _selectedGone = false;

  /// The selected group is no longer readable. It stays selected, without its
  /// messages, until the person picks another conversation.
  bool get selectedGone => _selectedGone;

  bool _stale = true;

  /// The list and its badges are from an earlier time (offline).
  bool get isStale => _stale;

  bool _groupsSupported = true;

  /// False on servers before 2.1, which only have the lounge.
  bool get groupsSupported => _groupsSupported;

  /// Unread messages elsewhere, leaving out muted conversations.
  int get unreadElsewhere => _list
      .where((c) => !c.muted && c.channelId != _selected.channelId)
      .fold(0, (sum, c) => sum + c.unreadCount);

  final Map<String?, ChatMessage> _latest = {};

  /// The newest message on this device, for the list.
  ChatMessage? latestIn(String? channelId) => _latest[channelId];

  final Map<String?, ChatLight> _lights = {};

  ChatLight lightOf(String? channelId) => _lights[channelId] ?? ChatLight.cats;

  /// What everybody's cat looks like.
  final CoatBook coats = CoatBook();

  Timer? _poll;
  bool _disposed = false;
  Future<void>? _refreshing;
  Future<void>? _catchingUp;

  /// Counts changes made here, and how many of them the shown list includes.
  int _changes = 0;
  int _listedChanges = 0;
  final Map<String?, DateTime?> _caughtUp = {};
  final Map<String?, String> _read = {};
  SyncService? _sync;

  /// Shows the stored list, then starts following the server.
  Future<void> start() async {
    _setForeground(true);
    final cached = await store.conversations();
    if (_disposed) return;
    // Unless the server was faster.
    if (_stale && cached.isNotEmpty) _apply(cached);
    await _quietly(_loadLooks());
    if (_disposed) return;
    await refresh();
  }

  Future<void> _loadLooks() async {
    final latest = await store.latestMessages();
    final lights = await store.lights();
    if (_disposed) return;
    latest.values.forEach(_keepLatest);
    for (final MapEntry(:key, :value) in lights.entries) {
      final light = ChatLight.values.asNameMap()[value];
      if (light != null) _lights.putIfAbsent(key, () => light);
    }
    notifyListeners();
  }

  /// Shows [message] in the list if it is the newest of its conversation.
  void noteMessage(ChatMessage message) {
    if (!_disposed && _keepLatest(message)) notifyListeners();
  }

  bool _keepLatest(ChatMessage message) {
    final known = _latest[message.channelId];
    if (known != null && ChatMessage.compare(message, known) <= 0) return false;
    _latest[message.channelId] = message;
    if (message.senderId != null) {
      coats.meet([Principal(kind: message.senderKind, id: message.senderId!)]);
    }
    return true;
  }

  /// Gives these people coats of their own.
  void meet(Iterable<Principal> cats) {
    if (coats.meet(cats) && !_disposed) notifyListeners();
  }

  void setLight(String? channelId, ChatLight light) {
    _lights[channelId] = light;
    notifyListeners();
    unawaited(_quietly(store.saveLight(channelId, light.name)));
  }

  set foreground(bool value) {
    _setForeground(value);
    if (value) unawaited(refresh());
  }

  void _setForeground(bool value) {
    _poll?.cancel();
    _poll = value && !_disposed
        ? Timer.periodic(pollInterval, (_) => unawaited(refresh()))
        : null;
  }

  void select(String? channelId) {
    if (_selectedGone) {
      if (channelId == _selected.channelId) return;
      // The unsent text was shown on the closed group's screen until now.
      unawaited(_quietly(store.saveDraft(_selected.channelId, '')));
    }
    _selectedGone = false;
    _selected = _list.firstWhere(
      (c) => c.channelId == channelId,
      orElse: () => Conversation(channelId: channelId),
    );
    notifyListeners();
  }

  /// Re-reads the list. Concurrent calls share one request.
  Future<void> refresh() =>
      _refreshing ??= _refresh().whenComplete(() => _refreshing = null);

  Future<void> _refresh() async {
    if (_disposed || !api.isSignedIn) return;
    try {
      List<Conversation> list;
      int seen;
      do {
        // A change made while the list was loading may not be in it.
        seen = _changes;
        list = await api.list();
        if (_disposed) return;
      } while (seen != _changes);
      _groupsSupported = true;
      _stale = false;
      list = await _keepUnconfirmed(list);
      if (_disposed) return;
      _apply(list);
      await _quietly(store.saveConversations(list));
      _listedChanges = seen;
      unawaited(_catchingUp ??=
          _catchUp(list).whenComplete(() => _catchingUp = null));
    } on ConversationException catch (e) {
      if (_disposed) return;
      if (e.isUnsupported) _groupsSupported = false;
      _stale = !e.isUnsupported;
      notifyListeners();
    } catch (e) {
      debugPrint('Conversation list failed: ${e.runtimeType}');
    }
  }

  void _apply(List<Conversation> list) {
    _list = list.isEmpty || !list.first.isLounge
        ? [const Conversation(), ...list]
        : list;
    for (final c in _list) {
      coats.meet(c.members);
      if (c.channelId != _selected.channelId) continue;
      _selected = c;
      _selectedGone = false;
    }
    notifyListeners();
  }

  /// Handles groups known here that [list] leaves out. The list is read in
  /// pages while its order changes, so one can be skipped by accident: only the
  /// server's explicit refusal deletes the local copy.
  Future<List<Conversation>> _keepUnconfirmed(List<Conversation> list) async {
    final listed = {for (final c in list) c.channelId};
    final known = {
      for (final id in await store.cachedGroups())
        id: Conversation(channelId: id),
      if (!_selectedGone) _selected.channelId: _selected,
      for (final c in _list) c.channelId: c,
    };
    final kept = <Conversation>[];
    for (final MapEntry(key: id, value: conversation) in known.entries) {
      if (id == null || listed.contains(id)) continue;
      try {
        await api.members(id);
        kept.add(conversation);
      } on ConversationException catch (e) {
        if (e.isForbidden) {
          await _forget(id);
        } else {
          kept.add(conversation);
        }
      }
    }
    return kept.isEmpty ? list : [...list, ...kept];
  }

  Future<void> _forget(String channelId) async {
    _caughtUp.remove(channelId);
    _read.remove(channelId);
    _latest.remove(channelId);
    _lights.remove(channelId);
    if (channelId == _selected.channelId) _selectedGone = true;
    _list = [for (final c in _list) if (c.channelId != channelId) c];
    await _quietly(store.dropGroup(channelId));
  }

  /// Catch-up for one conversation into [store]. The caller disposes it.
  SyncService syncFor(String? channelId, {ChatWebSocketService? socket}) =>
      SyncService(
        socketService: socket,
        localRepo: store.messages(channelId),
        channelId: channelId,
        httpClient: _client,
        tokenProvider: _token,
      );

  /// Keeps the other conversations readable offline. The selected one is caught
  /// up by its own connection.
  Future<void> _catchUp(List<Conversation> list) async {
    for (final c in list) {
      if (_disposed) return;
      if (c.channelId == _selected.channelId) {
        _caughtUp.remove(c.channelId);
        continue;
      }
      if (_caughtUp.containsKey(c.channelId) &&
          _caughtUp[c.channelId] == c.lastActivityAt) {
        continue;
      }
      final sync = _sync = syncFor(c.channelId);
      final caughtUp = await sync.sync() != null;
      if (caughtUp) _caughtUp[c.channelId] = c.lastActivityAt;
      sync.dispose();
      _sync = null;
      if (!caughtUp || _disposed) continue;
      final cached = await store.messages(c.channelId).getCachedMessages();
      // It may have been left meanwhile.
      if (cached.isNotEmpty && _list.any((l) => l.channelId == c.channelId)) {
        noteMessage(cached.last);
      }
    }
  }

  /// Records that [messageId] was on screen. Call only for a visible message.
  Future<void> markRead(String? channelId, String messageId) async {
    if (!_groupsSupported || _read[channelId] == messageId) return;
    _read[channelId] = messageId;
    try {
      await api.markRead(channelId, messageId);
      if (_disposed) return;
      _changes++;
      _update(channelId, (c) => c.copyWith(unreadCount: 0));
    } on ConversationException {
      // Try again the next time it is shown, unless a newer one was since.
      if (_read[channelId] == messageId) _read.remove(channelId);
    }
  }

  Future<void> setMuted(String? channelId, bool muted) async {
    await api.setMuted(channelId, muted);
    _changes++;
    _update(channelId, (c) => c.copyWith(muted: muted));
  }

  /// Starts a chat and selects it: a new group if [name] is given, otherwise
  /// the existing chat with exactly these people, or a new one.
  Future<void> startChat(List<Principal> members, {String name = ''}) async {
    final conversation = name.trim().isEmpty
        ? await api.startChat(members)
        : await api.create(name.trim(), members);
    if (_disposed) return;
    _changes++;
    _list = [
      ..._list.where((c) => c.isLounge),
      conversation,
      for (final c in _list)
        if (!c.isLounge && c.channelId != conversation.channelId) c,
    ];
    select(conversation.channelId);
    unawaited(refresh());
  }

  Future<void> rename(String channelId, String name) =>
      _change(() => api.rename(channelId, name));

  Future<void> addMember(String channelId, Principal member) =>
      _change(() => api.addMember(channelId, member));

  Future<void> removeMember(String channelId, Principal member) =>
      _change(() => api.removeMember(channelId, member));

  /// Leaves and deletes the local copy.
  Future<void> leave(String channelId) async {
    await api.leave(channelId);
    if (_disposed) return;
    _changes++;
    if (channelId == _selected.channelId) select(null);
    await _quietly(store.saveDraft(channelId, ''));
    await _forget(channelId);
    if (_disposed) return;
    notifyListeners();
    unawaited(refresh());
  }

  Future<void> _change(Future<void> Function() request) async {
    await request();
    _changes++;
    await refresh();
    // That may have joined a request that had already read the old list.
    if (_listedChanges != _changes) await refresh();
  }

  void _update(String? channelId, Conversation Function(Conversation) change) {
    if (_disposed) return;
    _apply([
      for (final c in _list) c.channelId == channelId ? change(c) : c,
    ]);
    unawaited(_quietly(store.saveConversations(_list)));
  }

  /// Storage is a convenience here: a failure must not break the list.
  static Future<void> _quietly(Future<void> work) async {
    try {
      await work;
    } catch (e) {
      debugPrint('Local storage failed: ${e.runtimeType}');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _sync?.dispose();
    if (_client == null) api.close();
    super.dispose();
  }
}
