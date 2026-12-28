import 'dart:async';

/// What this browser can do about Web Push.
enum WebPushSupport {
  /// Not a browser, or one without Web Push at all.
  none,

  /// An iPhone or iPad browser tab: Web Push works only once meowGram is
  /// added to the Home Screen and opened from there.
  homeScreenFirst,

  /// The person blocked notifications for this site in the browser's settings.
  blocked,

  /// It can ask, or already may.
  available,
}

/// The browser side of Web Push. Installed apps use FCM or ntfy instead, so
/// here nothing is supported.
class WebPushPlatform {
  WebPushSupport get support => WebPushSupport.none;

  /// The current subscription, as PushSubscription.toJSON() gives it.
  Future<Map<String, Object?>?> current() async => null;

  /// Asks for permission (call it straight from a tap) and subscribes.
  Future<Map<String, Object?>?> subscribe(String serverKey) async => null;

  /// Ends the subscription; returns its endpoint, if there was one.
  Future<String?> unsubscribe() async => null;

  /// Chats the person opened by tapping a notification while meowGram ran:
  /// the conversation's id, or null for the lounge.
  Stream<String?> get openedChats => const Stream.empty();

  /// The chat a tapped notification opened meowGram with, once: '' is the
  /// lounge, null means it wasn't opened from a notification.
  String? takeLaunchChat() => null;
}
