import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:workmanager/workmanager.dart';
import 'package:meowgram_client/src/auth/auth_state.dart';
import 'package:meowgram_client/src/auth/token_storage.dart';
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/config/server_config_controller.dart';
import 'package:meowgram_client/src/config/server_profile.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/conversation_api.dart';
import 'package:meowgram_client/src/services/notification_service.dart';
import 'package:meowgram_client/src/services/sync_service.dart';
import 'package:meowgram_client/src/storage/account_store.dart';

const String kBackgroundMessageSyncTask = 'com.purrbrews.meowgram.syncMessages';
const String kBackgroundSyncUniqueName = 'meowgram-sync-periodic';
const String _kCursorKey = 'meowgram_bg_sync_cursor';

/// Periodic background check for new messages in every conversation this person
/// can read (opt-in, Android only).
///
/// Enable with `--dart-define=ENABLE_BACKGROUND_SYNC=true`. Off by default:
/// FCM pushes are the primary notification path.
///
/// Safety rules for the background isolate:
/// - It never opens the Hive message cache (Hive is not multi-isolate safe; the
///   UI isolate owns it). The app's catch-up sync fills the cache on next launch.
/// - It keeps its own cursor in secure storage, one for all conversations
///   together (`scope=member`), tied to the account and server.
/// - It only alerts for unread messages from others in unmuted conversations.
/// - It does not refresh tokens; with an expired token it simply skips the run.
///
/// iOS is not supported: it would need BGTaskScheduler identifiers in Info.plist
/// and AppDelegate registration, and Apple discourages polling for chat.
class BackgroundMessageService {
  static const bool enabled = bool.fromEnvironment('ENABLE_BACKGROUND_SYNC');

  static bool get _platformSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Registers the periodic task when enabled; otherwise cancels any task left
  /// registered by an earlier build.
  static Future<void> configure() async {
    if (!_platformSupported) return;
    await Workmanager().initialize(callbackDispatcher);
    if (enabled) {
      await Workmanager().registerPeriodicTask(
        kBackgroundSyncUniqueName,
        kBackgroundMessageSyncTask,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
      );
    } else {
      await Workmanager().cancelByUniqueName(kBackgroundSyncUniqueName);
    }
  }

  /// Sign-out: the next account starts from its own first check.
  static Future<void> clearCheckpoint({FlutterSecureStorage? storage}) =>
      (storage ?? const FlutterSecureStorage()).delete(key: _kCursorKey);
}

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      await runBackgroundCheck();
      return true;
    } catch (e, stack) {
      debugPrint('Background sync error: $e\n$stack');
      return false;
    }
  });
}

/// One background run. Exposed for testing.
Future<void> runBackgroundCheck({
  TokenStorage? tokenStorage,
  FlutterSecureStorage? cursorStorage,
  http.Client? httpClient,
  Future<void> Function(int count, ChatMessage latest)? notify,
}) async {
  final tokens = await (tokenStorage ?? TokenStorage()).readTokens();
  if (tokens == null || tokens.accessToken.isEmpty || tokens.isExpired) {
    return; // Signed out or token expired: nothing we can do in the background.
  }

  final storage = cursorStorage ?? const FlutterSecureStorage();
  // This isolate starts fresh: apply the server a published build stored.
  await ServerConfigController(store: ServerProfileStore(storage: storage))
      .loadCached();
  if (AppConfig.needsServerSetup) return;

  final mySub = UserProfile.fromTokens(
    accessToken: tokens.accessToken,
    idToken: tokens.idToken,
  ).sub;
  final scope = AccountScope.current(mySub).id;
  var state = _Checkpoint.parse(await storage.read(key: _kCursorKey), scope);
  if (state == null) {
    // First run for this account and server: start watching from now.
    state = _Checkpoint(scope, DateTime.now().toUtc(), '', null);
    await storage.write(key: _kCursorKey, value: state.encode());
    return;
  }

  final client = httpClient ?? http.Client();
  final api = ConversationApi(
    tokenProvider: () => tokens.accessToken,
    client: client,
  );
  try {
    // Read first: without it there is no telling what is muted, so nothing is
    // fetched or skipped until it works.
    Map<String?, Conversation>? conversations;
    try {
      conversations = {for (final c in await api.list()) c.channelId: c};
    } on ConversationException catch (e) {
      // Before 2.1 there is only the lounge, and no mute.
      if (!e.isUnsupported) return;
    }

    final messages = <ChatMessage>[];
    while (true) {
      final uri = Uri.parse(AppConfig.syncUrl()).replace(
        queryParameters: {
          'after': state!.createdAt.toUtc().toIso8601String(),
          if (state.id.isNotEmpty) 'after_id': state.id,
          if (conversations != null) 'scope': 'member',
        },
      );
      final response = await client
          .get(
            uri,
            headers: {
              'Accept': 'application/json',
              'Authorization': 'Bearer ${tokens.accessToken}',
            },
          )
          .timeout(SyncService.requestTimeout);
      if (response.statusCode != 200) {
        debugPrint('Background sync stopped: HTTP ${response.statusCode}');
        break;
      }

      final batch = SyncService.parseMessages(
        jsonDecode(utf8.decode(response.bodyBytes)),
      );
      messages.addAll(batch);
      // A new membership revision means older history became readable or
      // unreadable. Either way it was said before this check, so it is not
      // news: this worker keeps its position instead of replaying it. (The app
      // itself fetches a new group's history when it opens.)
      final revision = response.headers['x-membership-version'];
      if (batch.isNotEmpty || revision != state.revision) {
        state = _Checkpoint(
          scope,
          batch.isEmpty ? state.createdAt : batch.last.createdAt,
          batch.isEmpty ? state.id : batch.last.id ?? '',
          revision,
        );
        await storage.write(key: _kCursorKey, value: state.encode());
      }
      if (batch.length < SyncService.pageSize) break;
    }

    final news = messages.where((m) {
      if (m.isFromSelf(mySub)) return false;
      if (conversations == null) return true;
      final conversation = conversations[m.channelId];
      // Not listed: left since. Nothing unread: already seen on some device.
      return conversation != null &&
          !conversation.muted &&
          conversation.unreadCount > 0;
    }).toList();
    if (news.isEmpty) return;

    if (notify != null) {
      await notify(news.length, news.last);
      return;
    }
    final notifications = NotificationService()..appInForeground = false;
    final latest = news.last;
    if (news.length > 1) {
      await notifications.showSummary(news.length, latest);
    } else {
      await notifications.showMessageNotification(
        latest,
        place: latest.channelId == null
            ? 'the lounge'
            : conversations![latest.channelId]!.title(mySub),
      );
    }
  } finally {
    if (httpClient == null) client.close();
  }
}

/// How far the background check has looked, for one account on one server.
class _Checkpoint {
  final String scope;
  final DateTime createdAt;
  final String id;

  /// The server's membership revision (`X-Membership-Version`) at that point.
  final String? revision;

  const _Checkpoint(this.scope, this.createdAt, this.id, this.revision);

  /// Null when there is none, or when it belongs to another account or server.
  static _Checkpoint? parse(String? raw, String scope) {
    if (raw == null) return null;
    Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      json = {'created_at': raw}; // The oldest installs stored only the time.
    }
    if (json is! Map) return null;
    // Versions before 2.1 stored no scope, and kept one across sign-outs.
    final stored = json['scope'];
    if (stored != null && stored != scope) return null;
    final at = DateTime.tryParse(json['created_at']?.toString() ?? '');
    if (at == null) return null;
    return _Checkpoint(
      scope,
      at,
      json['id']?.toString() ?? '',
      json['revision']?.toString(),
    );
  }

  String encode() => jsonEncode({
        'scope': scope,
        'created_at': createdAt.toUtc().toIso8601String(),
        'id': id,
        if (revision != null) 'revision': revision,
      });
}
