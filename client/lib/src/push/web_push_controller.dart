import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:meowgram_client/src/push/web_push_api.dart';
import 'package:meowgram_client/src/push/web_push_platform.dart';

/// Where notifications on this browser or Home Screen app stand.
enum WebPushState { unsupported, homeScreenFirst, blocked, off, working, on }

/// Turns Web Push on and off for the signed-in person, on this device only.
/// The browser keeps the subscription; the server only learns where to send.
class WebPushController extends ChangeNotifier {
  final WebPushPlatform platform;
  final WebPushApi api;

  /// The server's public key (its `web_push.key`).
  final String serverKey;

  WebPushState _state = WebPushState.off;
  String? _error;
  bool _disposed = false;

  WebPushController({
    required this.platform,
    required this.api,
    required this.serverKey,
  });

  WebPushState get state => _state;

  /// Why the last attempt failed, in words to show; null when it didn't.
  String? get error => _error;

  /// Reads how things stand, and renews an existing subscription with the
  /// server, which also makes this device the signed-in person's again.
  Future<void> start() async {
    switch (platform.support) {
      case WebPushSupport.none:
        return _set(WebPushState.unsupported);
      case WebPushSupport.homeScreenFirst:
        return _set(WebPushState.homeScreenFirst);
      case WebPushSupport.blocked:
        return _set(WebPushState.blocked);
      case WebPushSupport.available:
        break;
    }
    try {
      final current = await platform.current();
      if (current == null) return _set(WebPushState.off);
      _set(WebPushState.on);
      await api.register(current);
    } catch (_) {
      // Offline or a server problem: the next start tries again. Errors can
      // carry the endpoint, so none is kept or printed.
    }
  }

  /// Call it straight from a tap: Safari asks for permission only then.
  Future<void> turnOn() async {
    if (_state == WebPushState.working) return;
    _error = null;
    _set(WebPushState.working);
    try {
      final subscription = await platform.subscribe(serverKey);
      if (subscription == null) {
        _error = platform.support == WebPushSupport.blocked
            ? null
            : 'Notifications weren’t allowed.';
        return _set(platform.support == WebPushSupport.blocked
            ? WebPushState.blocked
            : WebPushState.off);
      }
      await api.register(subscription);
      _set(WebPushState.on);
    } on WebPushException catch (e) {
      _error = e.message;
      await _quietly(platform.unsubscribe);
      _set(WebPushState.off);
    } catch (_) {
      _error = 'You seem to be offline. Try again when connected.';
      await _quietly(platform.unsubscribe);
      _set(WebPushState.off);
    }
  }

  Future<void> turnOff() async {
    if (_state == WebPushState.working) return;
    _error = null;
    _set(WebPushState.working);
    try {
      final endpoint = await platform.unsubscribe();
      if (endpoint != null) await _quietly(() => api.unregister(endpoint));
    } catch (_) {
      // The browser keeps nothing either way; the server forgets the endpoint
      // the first time its push service says it's gone.
    }
    _set(WebPushState.off);
  }

  /// For signing out: the token is already gone, so only the browser forgets.
  /// The server drops the endpoint once its push service reports it gone.
  Future<void> forgetOnThisDevice() => _quietly(platform.unsubscribe);

  void _set(WebPushState value) {
    _state = value;
    if (!_disposed) notifyListeners();
  }

  static Future<void> _quietly(Future<Object?> Function() action) async {
    try {
      await action();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
