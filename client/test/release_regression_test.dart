// Regression tests for the 1.0.1 stability release (see runbook §12).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/auth/auth_state.dart';
import 'package:meowgram_client/src/auth/oidc_platform.dart';
import 'package:meowgram_client/src/auth/oidc_service.dart';
import 'package:meowgram_client/src/auth/token_storage.dart';
import 'package:meowgram_client/src/bloc/chat_bloc.dart';
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/config/server_profile.dart';
import 'package:meowgram_client/src/services/background_message_service.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/services/sync_service.dart';
import 'package:meowgram_client/src/storage/account_store.dart';
import 'package:meowgram_client/src/storage/local_message_repository.dart';
import 'support/fakes.dart';
import 'support/oidc_fixture.dart';

class FakeRedirectHelper implements OidcPlatformHelper {
  FakeRedirectHelper({this.fullPage = false, this.redirect});
  final bool fullPage;
  RedirectResult? redirect;
  PendingLogin? saved;

  @override
  bool get usesFullPageRedirect => fullPage;

  @override
  Future<String?> listenForAuthCode(
    String redirectUri, {
    required String expectedState,
  }) async => null;

  @override
  Future<void> savePendingLogin(PendingLogin pending) async => saved = pending;

  @override
  Future<RedirectResult?> takeRedirectResult() async {
    final r = redirect;
    redirect = null;
    return r;
  }

  @override
  void cancel() {}
}

TokenData expiredTokens() => TokenData(
  accessToken: jwt({'sub': 'me', 'preferred_username': 'whiskers'}),
  refreshToken: 'refresh-1',
  expiresAt: DateTime.now().subtract(const Duration(hours: 1)),
);

String tokenResponse({
  String access = 'new-access',
  String? refresh,
  String? idToken,
}) => jsonEncode({
  'access_token': access,
  'expires_in': 3600,
  if (idToken != null) 'id_token': idToken,
  if (refresh != null) 'refresh_token': refresh,
});

/// MockClient that 404s discovery (falls back to configured endpoints) and
/// delegates token requests to [onToken].
MockClient oidcClient(Future<http.Response> Function(http.Request) onToken) =>
    MockClient((req) async {
      if (req.url.path.endsWith('/jwks.json')) {
        return http.Response(publicKeys(), 200);
      }
      if (req.method == 'GET') return http.Response('not found', 404);
      return onToken(req);
    });

ChatMessage chat(
  String id,
  DateTime at, {
  String type = 'chat',
  String sender = 'other',
}) => ChatMessage(
  id: id,
  senderId: sender,
  username: sender,
  textContent: 'msg $id',
  createdAt: at,
  type: type,
);

class FakeSocket extends ChatWebSocketService {
  final StreamController<ChatMessage> msgs =
      StreamController<ChatMessage>.broadcast();
  final StreamController<SocketStatus> statuses =
      StreamController<SocketStatus>.broadcast();
  SocketStatus _s = SocketStatus.disconnected;

  @override
  SocketStatus get status => _s;
  @override
  Stream<ChatMessage> get messageStream => msgs.stream;
  @override
  Stream<SocketStatus> get statusStream => statuses.stream;
  @override
  void connect({String? customWsUrl, String? accessToken}) {}

  void emitStatus(SocketStatus s) {
    _s = s;
    statuses.add(s);
  }
}

void main() {
  group('AuthController offline-first session handling', () {
    test(
      'restores an expired session immediately and keeps it when offline',
      () async {
        final storage = TokenStorage(storage: MemSecureStorage());
        await storage.saveTokens(expiredTokens());
        final auth = AuthController(
          oidcService: OidcService(
            httpClient: oidcClient(
              (_) async => throw const SocketTimeoutLike(),
            ),
          ),
          platformHelper: FakeRedirectHelper(),
          tokenStorage: storage,
        );

        await auth.initialize();
        expect(
          auth.isAuthenticated,
          isTrue,
          reason: 'cached session must open without network',
        );

        await auth.refreshSession();
        expect(
          auth.isAuthenticated,
          isTrue,
          reason: 'a network failure must not log the user out',
        );
        expect(await storage.readTokens(), isNotNull);
        auth.dispose();
      },
    );

    test('logs out only when Authelia rejects the refresh token', () async {
      final storage = TokenStorage(storage: MemSecureStorage());
      await storage.saveTokens(expiredTokens());
      var hookRan = false;
      final auth = AuthController(
        oidcService: OidcService(
          httpClient: oidcClient(
            (_) async => http.Response('{"error":"invalid_grant"}', 400),
          ),
        ),
        platformHelper: FakeRedirectHelper(),
        tokenStorage: storage,
      )..addLogoutHook(() async => hookRan = true);

      await auth.initialize();
      await auth.refreshSession();

      expect(auth.isAuthenticated, isFalse);
      expect(await storage.readTokens(), isNull);
      expect(hookRan, isTrue, reason: 'logout hooks clear cache and push');
      auth.dispose();
    });

    test('concurrent refreshes share a single token request', () async {
      final storage = TokenStorage(storage: MemSecureStorage());
      await storage.saveTokens(expiredTokens());
      var tokenCalls = 0;
      final gate = Completer<void>();
      final auth = AuthController(
        oidcService: OidcService(
          httpClient: oidcClient((_) async {
            tokenCalls++;
            await gate.future;
            return http.Response(tokenResponse(refresh: 'refresh-2'), 200);
          }),
        ),
        platformHelper: FakeRedirectHelper(),
        tokenStorage: storage,
      );

      await auth.initialize(); // kicks off one background refresh
      final a = auth.refreshSession();
      final b = auth.refreshSession();
      gate.complete();
      await Future.wait([a, b]);

      expect(tokenCalls, 1);
      expect(auth.accessToken, 'new-access');
      expect((await storage.readTokens())!.refreshToken, 'refresh-2');
      auth.dispose();
    });

    test('takes tokens another window already refreshed, spending none',
        () async {
      // Authelia retires a refresh token once it's used, and ends the session
      // if a retired one comes back. The Home Screen app and a browser tab share
      // stored tokens, so the window that refreshes second must not reuse it.
      final storage = TokenStorage(storage: MemSecureStorage());
      await storage.saveTokens(TokenData(
        accessToken: jwt({'sub': 'me', 'preferred_username': 'whiskers'}),
        refreshToken: 'refresh-1',
        expiresAt: DateTime.now().add(const Duration(minutes: 30)),
      ));
      var tokenCalls = 0;
      final auth = AuthController(
        oidcService: OidcService(
          httpClient: oidcClient((_) async {
            tokenCalls++;
            return http.Response('{"error":"invalid_grant"}', 400);
          }),
        ),
        platformHelper: FakeRedirectHelper(),
        tokenStorage: storage,
      );
      await auth.initialize();

      final other = jwt({'sub': 'me', 'preferred_username': 'whiskers'});
      await storage.saveTokens(TokenData(
        accessToken: other,
        refreshToken: 'refresh-2',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
      ));
      await auth.refreshSession();

      expect(tokenCalls, 0);
      expect(auth.isAuthenticated, isTrue);
      expect(auth.accessToken, other);
      auth.dispose();
    });

    test('web: completes login from the redirect on startup', () async {
      String? sentVerifier;
      final auth = AuthController(
        oidcService: OidcService(
          httpClient: oidcClient((req) async {
            sentVerifier = req.bodyFields['code_verifier'];
            return http.Response(
              tokenResponse(refresh: 'r', idToken: signedIdToken()),
              200,
            );
          }),
        ),
        platformHelper: FakeRedirectHelper(
          fullPage: true,
          redirect: const RedirectResult(
            code: 'the-code',
            pending: PendingLogin(
              codeVerifier: 'stored-verifier',
              state: 's',
              nonce: 'expected-nonce',
              redirectUri: 'https://meow.example.home.arpa',
            ),
          ),
        ),
        tokenStorage: TokenStorage(storage: MemSecureStorage()),
      );

      await auth.initialize();
      expect(auth.isAuthenticated, isTrue);
      expect(sentVerifier, 'stored-verifier');
      auth.dispose();
    });

    test('web: login persists PKCE state and navigates the same tab', () async {
      final helper = FakeRedirectHelper(fullPage: true);
      bool? usedSameTab;
      final auth = AuthController(
        oidcService: OidcService(
          httpClient: oidcClient((_) async {
            fail('no token request expected before redirect');
          }),
        ),
        platformHelper: helper,
        tokenStorage: TokenStorage(storage: MemSecureStorage()),
        launcher: (uri, {required bool sameTab}) async {
          usedSameTab = sameTab;
          return true;
        },
      );

      await auth.loginWithPurrBrews();
      expect(usedSameTab, isTrue);
      expect(helper.saved, isNotNull);
      expect(helper.saved!.codeVerifier.length, greaterThanOrEqualTo(43));
      expect(helper.saved!.nonce, auth.pendingPkce!.nonce);
      auth.dispose();
    });
  });

  group('Token never shown in UI', () {
    test('redactToken strips credential query parameters', () {
      expect(
        ChatWebSocketService.redactToken(
          'wss://meow.example.home.arpa/ws?token=eyJ.secret.jwt',
        ),
        'wss://meow.example.home.arpa/ws',
      );
      expect(
        ChatWebSocketService.redactToken('ws://h/ws?x=1&token=abc'),
        'ws://h/ws?x=1',
      );
      expect(
        ChatWebSocketService.redactToken('wss://h/ws?ticket=short-lived'),
        'wss://h/ws',
      );
    });
  });

  group('Local cache hygiene', () {
    test('system, error and id-less frames are never cached', () async {
      final repo = AccountStore.memory().messages(null);
      final t = DateTime.utc(2026, 10, 7);
      await repo.saveMessages([
        chat('a', t),
        chat('h', t.add(const Duration(seconds: 1)), type: 'history'),
        ChatMessage(textContent: 'x pounced', type: 'system', createdAt: t),
        ChatMessage(textContent: 'oops', type: 'error', createdAt: t),
      ]);
      final cached = await repo.getCachedMessages();
      expect(cached.map((m) => m.id), ['a', 'h']);
    });
  });

  group('Catch-up sync', () {
    test('pages through gaps larger than one server page', () async {
      final socket = FakeSocket();
      final repo = AccountStore.memory().messages(null);
      final start = DateTime.utc(2026, 10, 7, 8);
      final seed = chat('seed', start);
      await repo.savePage([seed], SyncCursor.of(seed));

      final afters = <String>[];
      final client = MockClient((req) async {
        afters.add(req.url.queryParameters['after']!);
        final after = DateTime.parse(req.url.queryParameters['after']!);
        final remaining = 1200 - afters.length * 0; // total messages available
        final offset = after.difference(start).inSeconds.clamp(0, 1200);
        final count = (remaining - offset)
            .clamp(0, SyncService.pageSize)
            .toInt();
        final page = [
          for (var i = 1; i <= count; i++)
            chat(
              'm${offset + i}',
              start.add(Duration(seconds: offset + i)),
            ).toJson(),
        ];
        return http.Response(jsonEncode(page), 200);
      });

      final sync = SyncService(
        socketService: socket,
        localRepo: repo,
        httpClient: client,
      );
      final got = await sync.sync();

      expect(got!.length, 1200);
      expect(afters.length, 3, reason: '500 + 500 + 200');
      sync.dispose();
    });

    test('the history burst does not move the catch-up cursor', () async {
      final socket = FakeSocket();
      final repo = AccountStore.memory().messages(null);
      final old = chat('old', DateTime.utc(2026, 10, 7, 8));
      await repo.savePage([old], SyncCursor.of(old));

      String? requestedAfter;
      final sync = SyncService(
        socketService: socket,
        localRepo: repo,
        httpClient: MockClient((req) async {
          requestedAfter = req.url.queryParameters['after'];
          return http.Response('[]', 200);
        }),
      );

      // The burst lands in the cache before the catch-up request goes out.
      await repo.saveMessages([chat('fresh', DateTime.utc(2026, 10, 7, 12))]);
      socket.emitStatus(SocketStatus.connected);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(requestedAfter, '2026-10-07T07:59:55.000Z');
      sync.dispose();
    });
  });

  group('ChatBloc', () {
    test('notifies only for live chat from other people', () async {
      final socket = FakeSocket();
      final notified = <String>[];
      final bloc = ChatBloc(
        socketService: socket,
        localRepo: AccountStore.memory().messages(null),
        currentSubProvider: () => 'me',
        notifier: (m) async => notified.add(m.id!),
      );
      bloc.add(const ChatInitializeRequested(accessToken: 't'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final t = DateTime.utc(2026, 10, 7);
      socket.msgs
        ..add(chat('h1', t, type: 'history'))
        ..add(
          ChatMessage(textContent: 'x joined', type: 'system', createdAt: t),
        )
        ..add(chat('mine', t, sender: 'me'))
        ..add(chat('theirs', t, sender: 'other'));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(notified, ['theirs']);
      await bloc.close();
    });

    test(
      'initialization is idempotent (layout + screen both request it)',
      () async {
        final socket = FakeSocket();
        final bloc = ChatBloc(
          socketService: socket,
          localRepo: AccountStore.memory().messages(null),
          notifier: (_) async {},
        );
        bloc
          ..add(const ChatInitializeRequested(accessToken: 't'))
          ..add(const ChatInitializeRequested(accessToken: 't'));
        await Future<void>.delayed(const Duration(milliseconds: 20));

        socket.msgs.add(chat('one', DateTime.utc(2026, 10, 7)));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          bloc.state.messages.length,
          1,
          reason: 'a duplicate subscription would deliver it twice',
        );
        await bloc.close();
      },
    );

    test('same-length roster changes are emitted', () async {
      final socket = FakeSocket();
      final bloc = ChatBloc(
        socketService: socket,
        localRepo: AccountStore.memory().messages(null),
        notifier: (_) async {},
      );
      bloc.add(const ChatInitializeRequested(accessToken: 't'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      ChatMessage roster(String name) => ChatMessage(
        textContent: '',
        type: 'presence',
        createdAt: DateTime.now(),
        users: [UserPresence(username: name, sub: name)],
      );
      socket.msgs.add(roster('mittens'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      socket.msgs.add(roster('felix'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(bloc.state.activeUsers.single.username, 'felix');
      await bloc.close();
    });
  });

  group('Background check (opt-in)', () {
    test(
      'first run only records a cursor; later runs notify for others',
      () async {
        final tokens = TokenStorage(storage: MemSecureStorage());
        await tokens.saveTokens(
          TokenData(
            accessToken: jwt({'sub': 'me'}),
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
          ),
        );
        final cursorStore = MemSecureStorage();
        // A published build syncs only with the server it stored.
        await ServerProfileStore(storage: cursorStore).write(
          const ServerProfile(
            baseUrl: 'https://meow.example.home.arpa',
            issuer: 'https://authelia.example.home.arpa',
            clientId: 'meowgram',
          ),
        );
        addTearDown(() => AppConfig.useServer(null));
        var requests = 0;
        Uri? lastUrl;
        final client = MockClient((req) async {
          if (req.url.path == '/api/conversations') {
            return http.Response('', 404); // a server before 2.1
          }
          requests++;
          lastUrl = req.url;
          return http.Response(
            jsonEncode([
              chat('1', DateTime.utc(2026, 10, 7, 9), sender: 'me').toJson(),
              {
                ...chat('bot', DateTime.utc(2026, 10, 7, 9), sender: 'me').toJson(),
                'sender_kind': 'bot',
              },
              chat(
                '2',
                DateTime.utc(2026, 10, 7, 10),
                sender: 'felix',
              ).toJson(),
            ]),
            200,
          );
        });
        int? notifiedCount;

        Future<void> run() => runBackgroundCheck(
          tokenStorage: tokens,
          cursorStorage: cursorStore,
          httpClient: client,
          notify: (count, latest) async => notifiedCount = count,
        );

        await run();
        expect(requests, 0);
        expect(cursorStore.store, isNotEmpty);

        await run();
        expect(requests, 1);
        expect(notifiedCount, 2,
            reason: 'own human message excluded, colliding bot retained');
        expect(jsonDecode(cursorStore.store['meowgram_bg_sync_cursor']!), {
          'scope': hasLength(32),
          'created_at': '2026-10-07T10:00:00.000Z',
          'id': '2',
        });
        expect(lastUrl?.queryParameters, isNot(contains('scope')));
        expect(lastUrl?.origin, 'https://meow.example.home.arpa');
      },
    );

    test('a published build with no stored server makes no request', () async {
      final tokens = TokenStorage(storage: MemSecureStorage());
      await tokens.saveTokens(
        TokenData(
          accessToken: jwt({'sub': 'me'}),
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        ),
      );
      final cursorStore = MemSecureStorage();
      await cursorStore.write(
          key: 'meowgram_bg_sync_cursor', value: '2026-10-07T09:00:00Z');
      var requests = 0;
      await runBackgroundCheck(
        tokenStorage: tokens,
        cursorStorage: cursorStore,
        httpClient: MockClient((_) async {
          requests++;
          return http.Response('[]', 200);
        }),
        notify: (_, __) async {},
      );
      expect(requests, 0, reason: 'never send the token to a default host');
    });
  });
}

/// A stand-in for a network failure (not an OidcTokenRejectedException).
class SocketTimeoutLike implements Exception {
  const SocketTimeoutLike();
}
