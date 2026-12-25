import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/models/chat_message.dart';

/// Local OS notifications for incoming chat messages.
///
/// - Only shown while the app is in the background ([appInForeground] is kept
///   up to date by the app's lifecycle observer); in the foreground the message
///   is already on screen.
/// - Supported on Android, iOS and macOS. Elsewhere every call is a no-op.
/// - Callers decide *which* messages notify (ChatBloc: live chat from others).
class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _isInitialized = false;

  /// Updated from `didChangeAppLifecycleState`.
  bool appInForeground = true;

  /// Off where the ntfy app shows the alerts instead.
  static bool get isSupportedPlatform =>
      !kIsWeb &&
      !AppConfig.usesNtfyApp &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  Future<void> initialize() async {
    if (_isInitialized || !isSupportedPlatform) return;

    // White silhouette for the status bar (res/drawable/ic_stat_meowgram.xml).
    const android = AndroidInitializationSettings('@drawable/ic_stat_meowgram');
    const darwin = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    await _plugin.initialize(
      settings: const InitializationSettings(
        android: android,
        iOS: darwin,
        macOS: darwin,
      ),
      onDidReceiveNotificationResponse: (details) {
        // Tapping the notification simply opens the app.
      },
    );

    if (defaultTargetPlatform == TargetPlatform.android) {
      // Android 13+ runtime permission (POST_NOTIFICATIONS).
      await _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
    }

    _isInitialized = true;
  }

  /// [place] names the conversation: "the lounge" or the group's title.
  Future<void> showMessageNotification(
    ChatMessage message, {
    String place = 'the lounge',
  }) =>
      _show(message, '@${message.username ?? 'someone'} in $place');

  /// One alert for several messages, which may be from different conversations.
  Future<void> showSummary(int count, ChatMessage latest) => _show(
        ChatMessage(
          id: latest.id,
          textContent: '$count new messages',
          createdAt: latest.createdAt,
        ),
        AppConfig.appName,
      );

  Future<void> _show(ChatMessage message, String title) async {
    if (!isSupportedPlatform || appInForeground) return;
    if (!_isInitialized) await initialize();

    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'meowgram_messages',
        'Chat Messages',
        channelDescription: 'Notifications for incoming chat messages',
        importance: Importance.high,
        priority: Priority.high,
        showWhen: true,
        color: Color(0xFF6750A4),
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        threadIdentifier: 'messages',
      ),
      macOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        threadIdentifier: 'messages',
      ),
    );

    await _plugin.show(
      id: notificationIdFor(message),
      title: title,
      body: message.textContent,
      notificationDetails: details,
    );
  }

  /// Stable 31-bit id per message (String.hashCode is not stable across runs).
  static int notificationIdFor(ChatMessage message) {
    final key = message.id ?? message.createdAt.toIso8601String();
    var hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0x7fffffff;
    }
    return hash;
  }

  /// Removes all shown notifications (e.g. on logout).
  Future<void> cancelAll() async {
    if (!isSupportedPlatform || !_isInitialized) return;
    await _plugin.cancelAll();
  }
}
