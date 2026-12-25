// Setting up alerts in the ntfy app.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/screens/alerts_screen.dart';
import 'package:meowgram_client/src/services/alerts_api.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';

import 'support/chat_app.dart';
import 'support/fake_meowgram.dart';

void main() {
  late FakeMeowGram server;
  setUp(() => server = FakeMeowGram());

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(375, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: AlertsScreen(
          api: AlertsApi(
            path: '/api/alerts',
            tokenProvider: () => 'token',
            client: server.client,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows the person’s own topic and copies it', (tester) async {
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
    expect(find.text('meowgram-example'), findsOneWidget);
    expect(find.text('Server'), findsNothing);
    await tester.tap(find.byTooltip('Copy topic'));
    await tester.pump();
    expect(copied, 'meowgram-example');
    expect(find.text('Topic copied.'), findsOneWidget);
  });

  testWidgets('a household’s own ntfy server is shown too', (tester) async {
    server.alertServer = 'https://ntfy.example.home.arpa';
    await open(tester);
    expect(find.text('https://ntfy.example.home.arpa'), findsOneWidget);
  });

  testWidgets('sends a test, and says so when that fails', (tester) async {
    await open(tester);
    await tester.tap(find.text('Send me a test'));
    await tester.pumpAndSettle();
    expect(server.testAlerts, 1);
    expect(find.textContaining('Sent.'), findsOneWidget);

    server.testAlertStatus = 429;
    await tester.tap(find.text('Send me a test'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Sent.'), findsNothing);
    expect(find.textContaining('enough tests'), findsOneWidget);
  });

  testWidgets('offline, it can be tried again', (tester) async {
    server.offline = true;
    await open(tester);
    expect(find.textContaining('offline'), findsOneWidget);
    server.offline = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('meowgram-example'), findsOneWidget);
  });

  testWidgets('offered only by servers that send alerts', (tester) async {
    server.alerts = false;
    final app = await ChatApp.create(server: server);
    await app.pump(tester);
    expect(find.byTooltip('Set up alerts'), findsNothing);
    server.alerts = true;
    await app.media.refreshSettings();
    await tester.pump();
    expect(find.byTooltip('Set up alerts'), findsOneWidget);
    await app.close(tester);
  });
}
