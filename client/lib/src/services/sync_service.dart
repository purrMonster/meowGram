import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/storage/local_message_repository.dart';

/// Catch-up for one conversation over `GET /api/messages/sync`.
///
/// - The cursor marks what this service itself has fetched and stored. Messages
///   from the socket (live or the history burst) never move it, so they can't
///   hide a gap before them.
/// - Each page is stored before the cursor moves. A failure at any point only
///   means that the page is fetched again; duplicates are dropped by id.
/// - Without a cursor it fetches the whole retained history, which is also how
///   someone new to a group sees what was said before.
/// - With a socket, it runs on every connect and retries until it succeeds.
class SyncService {
  static const int pageSize = 500;
  static const Duration requestTimeout = Duration(seconds: 15);
  static const Duration retryDelay = Duration(seconds: 15);

  /// The server stamps a message when its transaction starts, so one that
  /// commits late can appear just behind a cursor. Each run looks back this far.
  static const Duration overlap = Duration(seconds: 5);
  static final DateTime _epoch = DateTime.utc(1970);

  final ChatWebSocketService? _socketService;
  final LocalMessageRepository _localRepo;
  final String? _channelId;
  final http.Client _httpClient;
  final bool _ownsClient;
  final String? _baseUrlOverride;
  String? _accessToken;

  /// Supplies the current access token; takes precedence over [setAccessToken].
  String? Function()? tokenProvider;

  /// Called when the server says this account may not read the conversation.
  void Function()? onForbidden;

  StreamSubscription<SocketStatus>? _statusSubscription;
  Future<List<ChatMessage>?>? _running;
  Timer? _retryTimer;
  final Completer<void> _stopped = Completer<void>();

  final StreamController<List<ChatMessage>> _syncCompletedController =
      StreamController<List<ChatMessage>>.broadcast();

  /// Each stored page of messages.
  Stream<List<ChatMessage>> get onSyncCompleted =>
      _syncCompletedController.stream;

  SyncService({
    ChatWebSocketService? socketService,
    required LocalMessageRepository localRepo,
    String? channelId,
    http.Client? httpClient,
    String? baseUrlOverride,
    String? accessToken,
    this.tokenProvider,
  }) : _socketService = socketService,
       _localRepo = localRepo,
       _channelId = channelId,
       _httpClient = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _baseUrlOverride = baseUrlOverride,
       _accessToken = accessToken {
    var previous = SocketStatus.disconnected;
    _statusSubscription = _socketService?.statusStream.listen((status) {
      final connected =
          previous != SocketStatus.connected &&
          status == SocketStatus.connected;
      previous = status;
      if (connected) unawaited(_syncOrRetry());
    });
  }

  /// Updates the authentication token used for catch-up synchronization.
  void setAccessToken(String? token) {
    _accessToken = token;
  }

  Future<void> _syncOrRetry() async {
    if (await sync() != null || _stopped.isCompleted) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(retryDelay, () {
      if (_socketService?.status == SocketStatus.connected) {
        unawaited(_syncOrRetry());
      }
    });
  }

  /// Fetches and stores everything after the cursor. Returns the messages, or
  /// null if it did not finish. Concurrent calls share one run.
  Future<List<ChatMessage>?> sync() =>
      _running ??= _run().whenComplete(() => _running = null);

  Future<List<ChatMessage>?> _run() async {
    try {
      final all = <ChatMessage>[];
      final start = await _localRepo.getCursor();
      var after = start?.createdAt.subtract(overlap) ?? _epoch;
      String? afterId;

      while (!_stopped.isCompleted) {
        final batch = await _fetchPage(after, afterId);
        if (batch == null || _stopped.isCompleted) return null;
        if (batch.isEmpty) return all;
        await _localRepo.savePage(batch, SyncCursor.of(batch.last));
        all.addAll(batch);
        if (!_syncCompletedController.isClosed) {
          _syncCompletedController.add(batch);
        }
        if (batch.length < pageSize) return all;
        after = batch.last.createdAt;
        afterId = batch.last.id;
      }
      return null;
    } catch (e) {
      debugPrint('SyncService: catch-up failed: ${e.runtimeType}');
      return null;
    }
  }

  Future<List<ChatMessage>?> _fetchPage(DateTime after, String? afterId) async {
    // The lounge is sent without a selector, as servers before 2.1 expect.
    final uri = Uri.parse(AppConfig.syncUrl(baseUrlOverride: _baseUrlOverride))
        .replace(
          queryParameters: {
            'after': after.toUtc().toIso8601String(),
            if (afterId != null && afterId.isNotEmpty) 'after_id': afterId,
            if (_channelId != null) 'channel_id': _channelId,
          },
        );

    while (!_stopped.isCompleted) {
      final token = tokenProvider?.call() ?? _accessToken;
      final response = await _httpClient
          .get(
            uri,
            headers: {
              'Accept': 'application/json',
              if (token != null && token.isNotEmpty)
                'Authorization': 'Bearer $token',
            },
          )
          .timeout(requestTimeout);
      switch (response.statusCode) {
        case 200:
          return parseMessages(jsonDecode(utf8.decode(response.bodyBytes)));
        case 429:
          // Keep this page's cursor: restarting the whole gap can repeatedly
          // exhaust the rate budget before ever reaching its end.
          final seconds =
              (int.tryParse(response.headers['retry-after'] ?? '') ?? 15).clamp(
                1,
                60,
              );
          await Future.any([
            Future<void>.delayed(Duration(seconds: seconds)),
            _stopped.future,
          ]);
        case 403:
          if (!_stopped.isCompleted) onForbidden?.call();
          return null;
        default:
          debugPrint('SyncService: HTTP ${response.statusCode}');
          return null;
      }
    }
    return null;
  }

  /// Accepts either a bare JSON array or `{"messages": [...]}`.
  static List<ChatMessage> parseMessages(Object? decoded) {
    final List<Object?> items;
    if (decoded is List) {
      items = decoded;
    } else if (decoded is Map && decoded['messages'] is List) {
      items = decoded['messages'] as List<Object?>;
    } else {
      items = const [];
    }
    return [
      for (final item in items)
        if (item is Map) ChatMessage.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  /// Disposes active listeners and streams.
  void dispose() {
    if (!_stopped.isCompleted) _stopped.complete();
    _statusSubscription?.cancel();
    _statusSubscription = null;
    _retryTimer?.cancel();
    _syncCompletedController.close();
    if (_ownsClient) {
      _httpClient.close();
    }
  }
}
