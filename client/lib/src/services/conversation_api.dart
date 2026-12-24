import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/models/conversation.dart';

/// A conversation request that failed. [message] is safe to show.
class ConversationException implements Exception {
  /// HTTP status, or 0 when the server could not be reached.
  final int status;
  const ConversationException(this.status);

  /// Not a member (any more), or no such group: the server doesn't say which.
  bool get isForbidden => status == 403;

  /// The server has no groups yet (before 2.1).
  bool get isUnsupported => status == 404;

  String get message => switch (status) {
        0 => 'You seem to be offline. Try again when connected.',
        400 => 'The server didn’t accept that. Check the name and people.',
        401 => 'Your session has expired. Try again in a moment.',
        403 => 'You’re not in this group any more.',
        404 => 'This server doesn’t support groups yet.',
        429 => 'Too many requests. Try again in a moment.',
        _ => 'The server had a problem. Try again in a moment.',
      };

  @override
  String toString() => 'ConversationException($status)';
}

/// Client for `/api/conversations` and `/api/principals`.
class ConversationApi {
  static const Duration timeout = Duration(seconds: 15);
  static const int maxNameLength = 100;

  final http.Client _client;
  final String? Function() _token;

  ConversationApi({
    required String? Function() tokenProvider,
    http.Client? client,
  })  : _client = client ?? http.Client(),
        _token = tokenProvider;

  bool get isSignedIn => _token()?.isNotEmpty ?? false;

  /// Every conversation: the lounge first, then groups by latest activity.
  Future<List<Conversation>> list() async => [
        for (final item in await _pages(
          Uri.parse(AppConfig.conversationsUrl),
          'conversations',
          const {'limit': '100'},
        ))
          Conversation.fromJson(item),
      ];

  Future<List<Principal>> members(String channelId) async => [
        for (final item in await _pages(
          _group(channelId, ['members']),
          'members',
          const {'limit': '100'},
        ))
          Principal.fromJson(item),
      ];

  /// People and bots whose name matches [query] (first page).
  Future<List<Principal>> search(String query) async {
    final uri = Uri.parse(AppConfig.principalsUrl)
        .replace(queryParameters: {'q': query, 'limit': '50'});
    final body = await _send('GET', uri) as Map;
    return [
      for (final p in body['principals'] as List) Principal.fromJson(p as Map),
    ];
  }

  /// Always a new group.
  Future<Conversation> create(String name, List<Principal> members) async =>
      Conversation.fromJson(
        await _send('POST', Uri.parse(AppConfig.conversationsUrl), {
          'name': name,
          'members': [for (final m in members) m.toRef()],
        }) as Map,
      );

  /// The existing unnamed chat with exactly these people, or a new one.
  Future<Conversation> startChat(List<Principal> members) async {
    final body = await _send('POST', _child(['start-chat']), {
      'members': [for (final m in members) m.toRef()],
    }) as Map;
    return Conversation.fromJson(body['conversation'] as Map);
  }

  /// An empty name clears it.
  Future<void> rename(String channelId, String name) => _send(
        'PATCH',
        _group(channelId, const []),
        {'name': name.trim().isEmpty ? null : name.trim()},
      );

  Future<void> addMember(String channelId, Principal member) =>
      _send('POST', _group(channelId, ['members']), member.toRef());

  Future<void> removeMember(String channelId, Principal member) => _send(
        'DELETE',
        _group(channelId, ['members', member.kind, member.id]),
      );

  Future<void> leave(String channelId) =>
      _send('POST', _group(channelId, ['leave']));

  Future<void> setMuted(String? channelId, bool muted) => _send(
        'PUT',
        _child([channelId ?? 'lounge', 'mute']),
        {'muted': muted},
      );

  Future<void> markRead(String? channelId, String messageId) => _send(
        'PUT',
        _child([channelId ?? 'lounge', 'read']),
        {'message_id': messageId},
      );

  void close() => _client.close();

  Uri _child(List<String> segments) => Uri.parse(
        [
          AppConfig.conversationsUrl.replaceAll(RegExp(r'/+$'), ''),
          ...segments.map(Uri.encodeComponent),
        ].join('/'),
      );

  Uri _group(String channelId, List<String> segments) =>
      _child([channelId, ...segments]);

  Future<List<Map<dynamic, dynamic>>> _pages(
    Uri uri,
    String key,
    Map<String, String> query,
  ) async {
    final items = <Map<dynamic, dynamic>>[];
    String? cursor;
    do {
      final body = await _send(
        'GET',
        uri.replace(queryParameters: {...query, if (cursor != null) 'cursor': cursor}),
      ) as Map;
      items.addAll((body[key] as List).cast<Map<dynamic, dynamic>>());
      cursor = body['next_cursor'] as String?;
    } while (cursor != null);
    return items;
  }

  /// Returns the decoded body, or null for an empty one.
  Future<Object?> _send(String method, Uri uri, [Object? body]) async {
    final request = http.Request(method, uri)
      ..headers['Accept'] = 'application/json'
      ..headers['Authorization'] = 'Bearer ${_token() ?? ''}';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final http.Response response;
    try {
      response = await http.Response.fromStream(
        await _client.send(request).timeout(timeout),
      ).timeout(timeout);
    } catch (_) {
      throw const ConversationException(0);
    }
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw ConversationException(response.statusCode);
    }
    if (response.bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      // Something that isn't meowGram answered (a captive portal, a proxy).
      throw const ConversationException(502);
    }
  }
}
