import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/auth/auth_state.dart';
import 'package:meowgram_client/src/auth/token_storage.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/screens/responsive_layout.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/services/conversations_controller.dart';
import 'package:meowgram_client/src/storage/account_store.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';

import 'fake_meowgram.dart';
import 'fakes.dart';

/// The signed-in chat screen on a fake server.
class ChatApp {
  final FakeMeowGram server;
  final AccountStore store;
  final ConversationsController conversations;
  final AuthController auth;
  final MediaService media;
  final List<FakeSocket> sockets = [];
  SocketStatus? onConnect = SocketStatus.connected;

  ChatApp._(this.server, this.store, this.conversations, this.auth, this.media);

  FakeSocket get socket => sockets.last;

  static Future<ChatApp> create({
    FakeMeowGram? server,
    AccountStore? store,
  }) async {
    final fake = server ?? FakeMeowGram();
    final tokens = TokenStorage(storage: MemSecureStorage());
    await tokens.saveTokens(
      TokenData(
        accessToken: jwt({'sub': me.id, 'preferred_username': me.label}),
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
      ),
    );
    final auth = AuthController(tokenStorage: tokens);
    await auth.initialize();
    final accountStore = store ?? AccountStore.memory();
    return ChatApp._(
      fake,
      accountStore,
      ConversationsController(
        store: accountStore,
        tokenProvider: () => auth.accessToken,
        client: fake.client,
      ),
      auth,
      MediaService(
        tokenProvider: () => auth.accessToken,
        thumbnails: accountStore.thumbnails,
        client: fake.client,
        retryUnit: Duration.zero,
      ),
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(1200, 900),
    ThemeData? theme,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? AppTheme.light,
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: textScale,
          child: child!,
        ),
        home: ResponsiveLayout(
          authController: auth,
          conversations: conversations,
          media: media,
          socketFactory: (channelId) {
            final socket =
                FakeSocket(channelId: channelId, onConnect: onConnect);
            sockets.add(socket);
            return socket;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Ends the test: unmounts, and stops every timer.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    conversations.dispose();
    media.dispose();
    auth.dispose();
    await tester.pump(const Duration(seconds: 1));
  }
}
