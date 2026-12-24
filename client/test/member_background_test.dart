// V19: the Android background check, and iPhones that use the ntfy app.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/auth/auth_state.dart';
import 'package:meowgram_client/src/auth/token_storage.dart';
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/config/server_profile.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/services/background_message_service.dart';

import 'support/fake_meowgram.dart';
import 'support/fakes.dart';

const cursorKey = 'meowgram_bg_sync_cursor';

void main() {
  late FakeMeowGram server;
  late MemSecureStorage storage;
  late TokenStorage tokens;
  late List<(int, String?)> alerts;

  Future<void> signIn(String sub) => tokens.saveTokens(TokenData(
        accessToken: jwt({'sub': sub}),
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
      ));
  Future<void> useServer(String host) =>
      ServerProfileStore(storage: storage).write(ServerProfile(
        baseUrl: 'https://$host',
        issuer: 'https://auth.example.home.arpa',
        clientId: 'meowgram',
      ));
  Map<String, dynamic> checkpoint() =>
      jsonDecode(storage.store[cursorKey]!) as Map<String, dynamic>;
  Future<void> run() => runBackgroundCheck(
        tokenStorage: tokens,
        cursorStorage: storage,
        httpClient: server.client,
        notify: (count, ChatMessage latest) async =>
            alerts.add((count, latest.channelId)),
      );
  DateTime soon(int seconds) =>
      DateTime.now().toUtc().add(Duration(seconds: seconds));

  setUp(() async {
    server = FakeMeowGram();
    storage = MemSecureStorage();
    tokens = TokenStorage(storage: MemSecureStorage());
    alerts = [];
    await signIn(me.id);
    await useServer('meow.example.home.arpa');
  });
  tearDown(() => AppConfig.useServer(null));

  void unread(String? channel) => server.readable[channel] =
      server.readable[channel]!.copyWith(unreadCount: 1);

  test('one check covers every readable conversation', () async {
    server.addGroup(groupA, unread: 1);
    unread(null);
    await run(); // starts watching
    server.messages.addAll([
      message(1, at: soon(1)),
      message(2, channel: groupA, at: soon(2)),
      message(3, channel: groupB, at: soon(3)), // not a member
    ]);
    await run();
    expect(alerts, [(2, groupA)]);
    expect(server.calls.where((c) => c.endsWith('/sync')), hasLength(1));
    await run();
    expect(alerts, hasLength(1), reason: 'each message alerts once');
  });

  test('own, muted and already read messages do not alert', () async {
    server
      ..addGroup(groupA, unread: 1, muted: true)
      ..addGroup(groupB, unread: 0);
    unread(null);
    await run();
    server.messages.addAll([
      message(1, channel: groupA, at: soon(1)),
      message(2, channel: groupB, at: soon(2)),
      message(3, sender: me.id, at: soon(3)),
    ]);
    await run();
    expect(alerts, isEmpty);

    // A bot with this person's id is still someone else.
    server.messages.add(message(4, sender: me.id, kind: 'bot', at: soon(4)));
    await run();
    expect(alerts, [(1, null)]);
  });

  test('pages through more than one page', () async {
    unread(null);
    await run();
    server.messages.addAll([for (var n = 1; n <= 501; n++) message(n, at: soon(n))]);
    await run();
    expect(alerts, [(501, null)]);
  });

  test('joining a group is not news, but records the new revision', () async {
    await run();
    await run();
    final before = checkpoint();
    server
      ..addGroup(groupA, unread: 1)
      ..messages.add(message(1, channel: groupA)); // said long before
    await run();
    expect(alerts, isEmpty);
    expect(checkpoint()['revision'], isNot(before['revision']));
    expect(checkpoint()['created_at'], before['created_at']);

    server.messages.add(message(2, channel: groupA, at: soon(1)));
    await run();
    expect(alerts, [(1, groupA)]);
  });

  test('without the mute settings it waits instead of guessing', () async {
    server.addGroup(groupA, unread: 1, muted: true);
    await run();
    final before = checkpoint();
    server.messages.add(message(1, channel: groupA, at: soon(1)));
    server.before =
        (r) async => server.offline = r.url.path.endsWith('/conversations');
    await run();
    expect(alerts, isEmpty);
    expect(checkpoint(), before);
  });

  test('another account or server starts afresh', () async {
    unread(null);
    await run();
    server.messages.add(message(1, at: soon(0)));
    final first = checkpoint()['scope'];

    await signIn('sub-luna');
    await run();
    expect(alerts, isEmpty);
    expect(checkpoint()['scope'], isNot(first));
    final second = checkpoint()['scope'];

    await useServer('other.example.home.arpa');
    await run();
    expect(alerts, isEmpty);
    expect(checkpoint()['scope'], isNot(second));
  });

  test('continues from the position 2.0.0 stored', () async {
    unread(null);
    storage.store[cursorKey] =
        jsonEncode({'created_at': '2026-12-01T00:00:00.000Z', 'id': 'x'});
    server.messages.add(message(1));
    await run();
    expect(alerts, [(1, null)]);
  });

  test('sign-out forgets the position', () async {
    await run();
    await BackgroundMessageService.clearCheckpoint(storage: storage);
    expect(storage.store, isNot(contains(cursorKey)));
  });

  test('ntfy mode is for iPhones only, and typos are refused', () {
    expect(AppConfig.usesNtfyAppFor('ntfy', TargetPlatform.iOS), isTrue);
    for (final other in [TargetPlatform.android, TargetPlatform.macOS]) {
      expect(AppConfig.usesNtfyAppFor('ntfy', other), isFalse);
    }
    expect(AppConfig.usesNtfyAppFor('fcm', TargetPlatform.iOS), isFalse);
    expect(() => AppConfig.usesNtfyAppFor('nfty', TargetPlatform.android),
        throwsStateError);
  });
}
