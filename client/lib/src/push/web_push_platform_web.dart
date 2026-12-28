import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'web_push_platform_stub.dart' show WebPushSupport;

export 'web_push_platform_stub.dart' show WebPushSupport;

/// Web Push through the page's service worker (web/sw.js), which shows the
/// alert and tells an open meowGram which chat was tapped.
class WebPushPlatform {
  /// The query parameter sw.js adds when it opens meowGram for a tap.
  static const launchParameter = 'chat';

  StreamController<String?>? _opened;

  bool _has(JSObject object, String name) => object.has(name);

  WebPushSupport get support {
    final window = web.window as JSObject;
    final navigator = web.window.navigator as JSObject;
    final complete = _has(navigator, 'serviceWorker') &&
        _has(window, 'PushManager') &&
        _has(window, 'Notification');
    if (!complete) {
      final agent = web.window.navigator.userAgent;
      final apple = agent.contains('iPhone') ||
          agent.contains('iPad') ||
          // iPadOS reports itself as a Mac, with touch.
          (agent.contains('Macintosh') &&
              web.window.navigator.maxTouchPoints > 1);
      return apple ? WebPushSupport.homeScreenFirst : WebPushSupport.none;
    }
    return web.Notification.permission == 'denied'
        ? WebPushSupport.blocked
        : WebPushSupport.available;
  }

  /// The page's service worker, or null when there is none (yet). `ready`
  /// would wait forever then, and sign-out waits on this.
  Future<web.PushManager?> _manager() async {
    final registration = await web.window.navigator.serviceWorker
        .getRegistration()
        .toDart
        .timeout(const Duration(seconds: 5));
    return registration?.pushManager;
  }

  Map<String, Object?> _json(web.PushSubscription subscription) {
    final json = globalContext['JSON'] as JSObject;
    final text =
        json.callMethod<JSString>('stringify'.toJS, subscription).toDart;
    return (jsonDecode(text) as Map).cast<String, Object?>();
  }

  Future<Map<String, Object?>?> current() async {
    if (support != WebPushSupport.available ||
        web.Notification.permission != 'granted') {
      return null;
    }
    final subscription = await (await _manager())?.getSubscription().toDart;
    return subscription == null ? null : _json(subscription);
  }

  Future<Map<String, Object?>?> subscribe(String serverKey) async {
    if (support != WebPushSupport.available) return null;
    // Safari asks only in answer to a tap, so this comes first.
    final answer = (await web.Notification.requestPermission().toDart).toDart;
    if (answer != 'granted') return null;
    final manager = await _manager();
    if (manager == null) return null;
    final key = _decodeKey(serverKey);
    var subscription = await manager.getSubscription().toDart;
    if (subscription != null && !_sameKey(subscription, key)) {
      // Made for another server key: the server can't sign for it.
      await subscription.unsubscribe().toDart;
      subscription = null;
    }
    subscription ??= await manager
        .subscribe(web.PushSubscriptionOptionsInit(
          userVisibleOnly: true,
          applicationServerKey: key.toJS,
        ))
        .toDart;
    return _json(subscription);
  }

  bool _sameKey(web.PushSubscription subscription, Uint8List key) {
    final current = subscription.options.applicationServerKey;
    if (current == null) return false;
    final bytes = current.toDart.asUint8List();
    if (bytes.length != key.length) return false;
    for (var i = 0; i < key.length; i++) {
      if (bytes[i] != key[i]) return false;
    }
    return true;
  }

  Future<String?> unsubscribe() async {
    if (support != WebPushSupport.available) return null;
    final subscription = await (await _manager())?.getSubscription().toDart;
    if (subscription == null) return null;
    final endpoint = subscription.endpoint;
    await subscription.unsubscribe().toDart;
    return endpoint;
  }

  Stream<String?> get openedChats {
    final existing = _opened;
    if (existing != null) return existing.stream;
    final controller = StreamController<String?>.broadcast();
    _opened = controller;
    final navigator = web.window.navigator as JSObject;
    if (_has(navigator, 'serviceWorker')) {
      web.window.navigator.serviceWorker.addEventListener(
        'message',
        ((web.MessageEvent event) {
          final data = event.data.dartify();
          if (data is Map && data['type'] == 'meowgram-open-chat') {
            final chat = data['chat'];
            controller.add(chat is String && chat.isNotEmpty ? chat : null);
          }
        }).toJS,
      );
    }
    return controller.stream;
  }

  String? takeLaunchChat() {
    final uri = Uri.base;
    final chat = uri.queryParameters[launchParameter];
    if (chat == null) return null;
    // Leave the address as it was, so a reload doesn't open the chat again.
    final query = Map.of(uri.queryParameters)..remove(launchParameter);
    final clean = uri.replace(queryParameters: query.isEmpty ? null : query);
    web.window.history.replaceState(
      null,
      '',
      clean.toString().replaceFirst(RegExp(r'\?$'), ''),
    );
    return chat;
  }

  static Uint8List _decodeKey(String key) {
    final padded = key.padRight((key.length + 3) ~/ 4 * 4, '=');
    return base64Url.decode(padded);
  }
}
