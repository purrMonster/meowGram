import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/services/sync_service.dart';

const groupA = '00000000-0000-4000-8000-00000000000a';
const groupB = '00000000-0000-4000-8000-00000000000b';

const me = Principal(kind: 'human', id: 'sub-me', label: 'whiskers');
const felix = Principal(kind: 'human', id: 'sub-felix', label: 'felix');
const luna = Principal(kind: 'human', id: 'sub-luna', label: 'luna');

/// Same id as a person, to catch code that forgets the kind.
const kettle = Principal(kind: 'bot', id: 'sub-felix', label: 'kettle');

/// A message as the server stores it. [n] orders ids and times.
Map<String, dynamic> message(
  int n, {
  String? channel,
  String sender = 'sub-felix',
  String kind = 'human',
  String? text,
  DateTime? at,
}) =>
    {
      'id': '00000000-0000-4000-9000-${n.toString().padLeft(12, '0')}',
      'sender_id': sender,
      'sender_kind': kind,
      'username': 'felix',
      'text_content': text ?? 'message $n',
      'created_at':
          (at ?? DateTime.utc(2026, 12, 1).add(Duration(minutes: n)))
              .toIso8601String(),
      'channel_id': channel,
    };

/// The server's HTTP side, as one signed-in person sees it.
class FakeMeowGram {
  final Map<String?, Conversation> readable = {null: const Conversation()};
  final List<Map<String, dynamic>> messages = [];
  final List<Principal> people = [me, felix, luna, kettle];
  final List<String> calls = [];
  final Map<String?, String> read = {};
  bool offline = false;
  bool hasGroups = true;
  int revision = 1;

  /// Photos and videos: off unless set, like the server.
  bool hasMedia = false;

  bool alerts = true;
  String alertServer = 'https://ntfy.sh';
  int testAlertStatus = 204;
  int testAlerts = 0;

  /// The setup code for the iPhone Shortcut, as the server keeps it.
  int shareKeys = 0;
  bool hasShareKey = false;

  /// Stored files by media id, and what they were sent with.
  final Map<String, List<int>> files = {};
  final Map<String, Map<String, dynamic>> _byUploadKey = {};

  /// Answers for the next uploads and downloads, before the real ones.
  final List<int> mediaFailures = [];
  int uploads = 0;

  /// Runs before a request is answered, to interleave other events.
  Future<void> Function(http.Request request)? before;

  late final MockClient client = MockClient(_handle);

  void addGroup(
    String id, {
    String? name,
    List<Principal> members = const [me, felix],
    DateTime? activity,
    int unread = 0,
    bool muted = false,
  }) {
    readable[id] = Conversation(
      channelId: id,
      name: name,
      memberCount: members.length,
      members: members,
      lastActivityAt: activity ?? DateTime.utc(2026, 12),
      unreadCount: unread,
      muted: muted,
    );
    revision++;
  }

  void removeMe(String id) {
    readable.remove(id);
    revision++;
  }

  static http.Response _json(Object? body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  Future<http.Response> _handle(http.Request r) async {
    calls.add('${r.method} ${r.url.path}');
    await before?.call(r);
    if (offline) throw http.ClientException('offline');
    final path = r.url.pathSegments;
    if (path.last == 'client-config') {
      return _json({
        if (alerts) 'alerts_path': '/api/alerts',
        if (hasMedia)
          'media': {
            'path': '/api/media',
            'image_max_bytes': 5000,
            'video_max_bytes': 9000,
            'share_key_path': '/api/share-key',
          },
      });
    }
    if (path[1] == 'media') return _media(r);
    if (path[1] == 'alerts') return _alerts(r);
    if (path[1] == 'share-key') return _shareKey(r);
    if (path.last == 'sync') return _sync(r.url.queryParameters);
    if (!hasGroups) return http.Response('', 404);
    if (path[1] == 'principals') {
      final q = r.url.queryParameters['q']!;
      return _json({
        'principals': [
          for (final p in people)
            if (p.label.contains(q)) p.toJson(),
        ],
        'next_cursor': null,
      });
    }
    final body = r.body.isEmpty ? null : jsonDecode(r.body) as Map;
    if (path.length == 2 && r.method == 'GET') {
      final groups = readable.values.where((c) => !c.isLounge).toList()
        ..sort((a, b) => b.lastActivityAt!.compareTo(a.lastActivityAt!));
      return _json({
        'conversations': [
          for (final c in [readable[null]!, ...groups]) c.toJson(),
        ],
        'next_cursor': null,
      });
    }
    if (path.length == 2 || path[2] == 'start-chat') {
      final members = [
        me,
        for (final ref in body!['members'] as List)
          people.firstWhere((p) => p.kind == ref['kind'] && p.id == ref['id']),
      ];
      final id = path.length == 2 ? groupB : groupA;
      addGroup(
        id,
        name: body['name'] as String?,
        members: members,
        activity: DateTime.utc(2026, 12, 20),
      );
      final c = readable[id]!.toJson();
      return path.length == 2
          ? _json(c, 201)
          : _json({'conversation': c, 'created': true});
    }
    final id = path[2] == 'lounge' ? null : path[2];
    final c = readable[id];
    if (c == null) return _json({'error': 'forbidden'}, 403);
    Conversation change({String? name, List<Principal>? members, bool? muted}) =>
        readable[id] = Conversation(
          channelId: id,
          name: name ?? c.name,
          memberCount: (members ?? c.members).length,
          members: members ?? c.members,
          lastActivityAt: c.lastActivityAt,
          unreadCount: c.unreadCount,
          muted: muted ?? c.muted,
        );
    switch ((r.method, path.length > 3 ? path[3] : '')) {
      case ('PATCH', ''):
        return _json(change(name: body!['name'] as String? ?? '').toJson());
      case ('GET', 'members'):
        return _json({
          'members': [for (final m in c.members) m.toJson()],
          'next_cursor': null,
        });
      case ('POST', 'members'):
        change(members: [
          ...c.members,
          people.firstWhere(
            (p) => p.kind == body!['kind'] && p.id == body['id'],
          ),
        ]);
      case ('DELETE', 'members'):
        change(members: [
          for (final m in c.members)
            if (m.kind != path[4] || m.id != path[5]) m,
        ]);
      case ('POST', 'leave'):
        removeMe(id!);
      case ('PUT', 'mute'):
        change(muted: body!['muted'] as bool);
      case ('PUT', 'read'):
        read[id] = body!['message_id'] as String;
        readable[id] = c.copyWith(unreadCount: 0);
    }
    return http.Response('', 204);
  }

  http.Response _shareKey(http.Request r) {
    switch (r.method) {
      case 'POST':
        hasShareKey = true;
        return _json({'key': 'mgs_example${++shareKeys}'}, 201);
      case 'DELETE':
        hasShareKey = false;
        return http.Response('', 204);
    }
    if (!hasShareKey) return _json({'error': 'no_key'}, 404);
    return _json({
      'created_at': '2030-01-01T12:00:00Z',
      'expires_at': '2031-01-01T12:00:00Z',
      'last_used_at': null,
    });
  }

  http.Response _alerts(http.Request r) {
    if (r.method == 'GET') {
      return _json({'server': alertServer, 'topic': 'meowgram-example'});
    }
    testAlerts++;
    return http.Response('', testAlertStatus);
  }

  http.Response _media(http.Request r) {
    if (!(r.headers['Authorization'] ?? '').startsWith('Bearer ey')) {
      return _json({}, 401);
    }
    if (mediaFailures.isNotEmpty) {
      return _json({}, mediaFailures.removeAt(0));
    }
    if (r.method == 'GET') {
      final [_, _, id, form] = r.url.pathSegments;
      final channel = messages
          .firstWhere((m) => (m['media'] as Map?)?['id'] == id)['channel_id'];
      final file = files[id];
      if (!readable.containsKey(channel)) return _json({}, 404);
      if (file == null) return _json({}, 410);
      calls.last = 'GET $form';
      return http.Response.bytes(file, 200);
    }
    final body = latin1.decode(r.bodyBytes);
    String? field(String name) => RegExp(
          'name="$name"\r\n(?:.+\r\n)*\r\n([^]*?)\r\n--',
        ).firstMatch(body)?.group(1);
    final channel = field('channel_id');
    if (!readable.containsKey(channel)) return _json({}, 403);
    final posted = _byUploadKey.putIfAbsent(field('upload_key')!, () {
      uploads++;
      final n = 500 + uploads;
      final id = '00000000-0000-4000-a000-${'$n'.padLeft(12, '0')}';
      files[id] = latin1.encode(field('file')!);
      final caption = utf8.decode(latin1.encode(field('caption') ?? ''));
      final m = message(n, channel: channel, sender: me.id)
        ..['text_content'] = '📷 Photo${caption.isEmpty ? '' : ': $caption'}'
        ..['media'] = {'id': id, 'kind': 'image', 'caption': caption};
      messages.add(m);
      return m;
    });
    return _json(posted, 201);
  }

  http.Response _sync(Map<String, String> query) {
    final member = query['scope'] == 'member';
    final channel = query['channel_id'];
    if (!member && !readable.containsKey(channel)) {
      return _json({'error': 'forbidden'}, 403);
    }
    final after = DateTime.parse(query['after']!);
    final afterId = query['after_id'];
    final rows = messages.where((m) {
      final inScope = member
          ? readable.containsKey(m['channel_id'])
          : m['channel_id'] == channel;
      final at = DateTime.parse(m['created_at'] as String);
      return inScope &&
          (at.isAfter(after) ||
              (afterId != null &&
                  at.isAtSameMomentAs(after) &&
                  (m['id'] as String).compareTo(afterId) > 0));
    }).toList()
      ..sort((a, b) {
        final t = (a['created_at'] as String).compareTo(b['created_at'] as String);
        return t != 0 ? t : (a['id'] as String).compareTo(b['id'] as String);
      });
    return http.Response(
      jsonEncode(rows.take(SyncService.pageSize).toList()),
      200,
      headers: {if (member) 'x-membership-version': '$revision'},
    );
  }
}

/// The socket side: tests decide what arrives and when.
class FakeSocket extends ChatWebSocketService {
  final _messages = StreamController<ChatMessage>.broadcast();
  final _statuses = StreamController<SocketStatus>.broadcast();
  final List<String> sent = [];
  int connects = 0;
  bool isDisposed = false;

  /// Reached on [connect]; null leaves it connecting.
  SocketStatus? onConnect;

  FakeSocket({super.channelId, this.onConnect = SocketStatus.connected});

  SocketStatus _status = SocketStatus.disconnected;

  @override
  SocketStatus get status => _status;
  @override
  Stream<ChatMessage> get messageStream => _messages.stream;
  @override
  Stream<SocketStatus> get statusStream => _statuses.stream;

  @override
  void connect({String? customWsUrl, String? accessToken}) {
    connects++;
    if (onConnect != null) emitStatus(onConnect!);
  }

  @override
  void reconnectNow({String? customWsUrl, String? accessToken}) => connect();

  @override
  void disconnect() => emitStatus(SocketStatus.disconnected);

  @override
  void sendMessage(String text) => sent.add(text);

  void emitStatus(SocketStatus status) {
    _status = status;
    if (!_statuses.isClosed) _statuses.add(status);
  }

  void emit(Map<String, dynamic> message, {String type = 'chat'}) =>
      _messages.add(ChatMessage.fromJson({...message, 'type': type}));

  @override
  void dispose() {
    isDisposed = true;
    _messages.close();
    _statuses.close();
    super.dispose();
  }
}
