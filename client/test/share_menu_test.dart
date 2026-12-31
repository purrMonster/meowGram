// Setting up "Send to meowGram" in the iPhone share menu.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/screens/share_menu_screen.dart';
import 'package:meowgram_client/src/services/share_key_api.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';

import 'support/chat_app.dart';
import 'support/fake_meowgram.dart';

void main() {
  late FakeMeowGram server;
  setUp(() => server = FakeMeowGram());

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(375, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: ShareMenuScreen(
          key: UniqueKey(),
          api: ShareKeyApi(
            path: '/api/share-key',
            tokenProvider: () => 'token',
            client: server.client,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('makes a code that holds the server’s address, and copies it',
      (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await open(tester);
    expect(find.text('Add the Shortcut'), findsNothing);
    await tester.tap(find.text('Make a code'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Copy setup code'));
    await tester.pump();
    final origin = Uri.parse(AppConfig.apiBaseUrl).origin;
    expect(copied, '$origin#mgs_example1');
    expect(find.text('$origin/send-to-meowgram.shortcut'), findsOneWidget);
    expect(find.text('Get the Shortcut'), findsOneWidget);
    expect(find.text('Paste the code into it'), findsOneWidget);
  });

  testWidgets('a code is never shown again, and can be turned off',
      (tester) async {
    server.hasShareKey = true;
    await open(tester);
    expect(find.text('Already set up'), findsOneWidget);
    expect(find.textContaining('mgs_'), findsNothing);
    await tester.tap(find.text('Turn off'));
    await tester.pumpAndSettle();
    expect(server.hasShareKey, isFalse);
    expect(find.text('Already set up'), findsNothing);
    expect(find.text('Make a code'), findsOneWidget);
  });

  testWidgets('says so when offline', (tester) async {
    await open(tester);
    server.offline = true;
    await tester.tap(find.text('Make a code'));
    await tester.pumpAndSettle();
    expect(find.textContaining('offline'), findsOneWidget);
    server.offline = false;
    await tester.tap(find.text('Make a code'));
    await tester.pumpAndSettle();
    expect(find.textContaining('mgs_example1'), findsOneWidget);
  });

  testWidgets('offered on Apple devices, when the server takes photos',
      (tester) async {
    final app = await ChatApp.create(server: server);
    await app.pump(tester);
    expect(find.byTooltip('Add to the share menu'), findsNothing);
    server.hasMedia = true;
    await app.media.refreshSettings();
    await tester.pump();
    expect(
      find.byTooltip('Add to the share menu'),
      defaultTargetPlatform == TargetPlatform.iOS
          ? findsOneWidget
          : findsNothing,
    );
    await app.close(tester);
  }, variant: const TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.android,
  }));
}
