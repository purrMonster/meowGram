import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/push/web_push_api.dart';
import 'package:meowgram_client/src/push/web_push_controller.dart';
import 'package:meowgram_client/src/push/web_push_platform.dart';
import 'package:meowgram_client/src/screens/web_push_screen.dart';

const _key =
    'BNcRdreALRFXTkOOUHK1EtK2wtaz5Ry4YfYCA_0QTpQtUbVlUls0VJXg7A8u-Ts1XbjhazAkj7I99e8QcYP7DkM';

class FakePlatform implements WebPushPlatform {
  WebPushSupport supportValue;
  Map<String, Object?>? existing;
  bool grant;
  final List<String> calls = [];

  FakePlatform({
    this.supportValue = WebPushSupport.available,
    this.existing,
    this.grant = true,
  });

  static Map<String, Object?> subscription(String endpoint) => {
        'endpoint': endpoint,
        'expirationTime': null,
        'keys': {'p256dh': 'BPoint', 'auth': 'secret'},
      };

  @override
  WebPushSupport get support => supportValue;
  @override
  Future<Map<String, Object?>?> current() async => existing;
  @override
  Future<Map<String, Object?>?> subscribe(String serverKey) async {
    calls.add('subscribe $serverKey');
    if (!grant) return null;
    return existing = subscription('https://web.push.apple.com/new');
  }

  @override
  Future<String?> unsubscribe() async {
    calls.add('unsubscribe');
    final endpoint = existing?['endpoint'] as String?;
    existing = null;
    return endpoint;
  }

  @override
  Stream<String?> get openedChats => const Stream.empty();
  @override
  String? takeLaunchChat() => null;
}

typedef Sent = ({String method, Map<String, Object?> body, String? auth});

(WebPushController, List<Sent>) build(FakePlatform platform,
    {int status = 204}) {
  final sent = <Sent>[];
  final api = WebPushApi(
    path: '/api/push/web',
    tokenProvider: () => 'access',
    client: MockClient((request) async {
      sent.add((
        method: request.method,
        body: (jsonDecode(request.body) as Map).cast<String, Object?>(),
        auth: request.headers['Authorization'],
      ));
      return http.Response('', status);
    }),
  );
  return (
    WebPushController(platform: platform, api: api, serverKey: _key),
    sent
  );
}

void main() {
  test('settings come only with a path and a real key', () {
    expect(WebPushSettings.fromJson({'path': '/api/push/web', 'key': _key}),
        const WebPushSettings(path: '/api/push/web', key: _key));
    for (final bad in [
      null,
      {'path': '/api/push/web'},
      {'path': 'https://elsewhere.example/x', 'key': _key},
      {'path': '/api/push/web', 'key': 'short'},
      {'path': '/api/push/web', 'key': '$_key<script>'},
    ]) {
      expect(WebPushSettings.fromJson(bad), isNull, reason: '$bad');
    }
  });

  test('turning on subscribes with the server key and registers it', () async {
    final platform = FakePlatform();
    final (controller, sent) = build(platform);
    await controller.start();
    expect(controller.state, WebPushState.off);
    await controller.turnOn();
    expect(controller.state, WebPushState.on);
    expect(platform.calls, ['subscribe $_key']);
    expect(sent.single.method, 'PUT');
    expect(sent.single.auth, 'Bearer access');
    expect(sent.single.body['endpoint'], 'https://web.push.apple.com/new');
  });

  test('an existing subscription is renewed on start', () async {
    final platform = FakePlatform(
        existing: FakePlatform.subscription('https://web.push.apple.com/old'));
    final (controller, sent) = build(platform);
    await controller.start();
    expect(controller.state, WebPushState.on);
    expect(sent.single.body['endpoint'], 'https://web.push.apple.com/old');
  });

  test('a refused permission or a refusing server leaves it off', () async {
    final refused = FakePlatform(grant: false);
    final (first, _) = build(refused);
    await first.turnOn();
    expect(first.state, WebPushState.off);
    expect(first.error, isNotNull);

    final platform = FakePlatform();
    final (second, _) = build(platform, status: 400);
    await second.turnOn();
    expect(second.state, WebPushState.off);
    expect(second.error, contains('isn’t supported'));
    expect(platform.calls.last, 'unsubscribe',
        reason: 'no browser subscription the server doesn’t know');
  });

  test('turning off unsubscribes and tells the server', () async {
    final platform = FakePlatform(
        existing: FakePlatform.subscription('https://web.push.apple.com/old'));
    final (controller, sent) = build(platform);
    await controller.start();
    await controller.turnOff();
    expect(controller.state, WebPushState.off);
    expect(sent.last.method, 'DELETE');
    expect(sent.last.body, {'endpoint': 'https://web.push.apple.com/old'});
  });

  testWidgets('a browser tab on an iPhone is sent to the Home Screen first',
      (tester) async {
    final (controller, _) =
        build(FakePlatform(supportValue: WebPushSupport.homeScreenFirst));
    await controller.start();
    await tester
        .pumpWidget(MaterialApp(home: WebPushScreen(controller: controller)));
    expect(find.text('Add meowGram to your Home Screen first'), findsOneWidget);
    expect(find.text('Turn on notifications'), findsNothing);
  });

  testWidgets('the button turns notifications on', (tester) async {
    final (controller, _) = build(FakePlatform());
    await controller.start();
    await tester.pumpWidget(MaterialApp(
      home: WebPushScreen(controller: controller, onUseNtfy: () {}),
    ));
    await tester.tap(find.text('Turn on notifications'));
    await tester.pumpAndSettle();
    expect(find.text('Notifications are on for this device.'), findsOneWidget);
    expect(find.text('Set up ntfy instead'), findsOneWidget);
  });
}
