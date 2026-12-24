// The look: readable colours, room for large text, iPhone edges, and how
// messages are grouped.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/platform/inset_media_query.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/connection_banner.dart';

import 'support/chat_app.dart';
import 'support/fake_meowgram.dart';

double contrast(Color a, Color b) {
  final (x, y) = (a.computeLuminance() + 0.05, b.computeLuminance() + 0.05);
  return x > y ? x / y : y / x;
}

void main() {
  for (final (name, theme) in [
    ('light', AppTheme.light),
    ('dark', AppTheme.dark),
  ]) {
    test('$name: text has a contrast of at least 4.5 to 1', () {
      final c = theme.colorScheme;
      final chat = theme.extension<ChatColors>()!;
      final pairs = {
        'primary button': (c.onPrimary, c.primary),
        'selected chat': (c.onPrimaryContainer, c.primaryContainer),
        'error box': (c.onErrorContainer, c.errorContainer),
        'snack bar': (c.onInverseSurface, c.inverseSurface),
        'bar': (chat.onHeader, chat.header),
        'bar, second line': (chat.onHeaderMuted, chat.header),
        'own message': (chat.onOwnBubble, chat.ownBubble),
        'own time': (chat.ownBubbleMuted, chat.ownBubble),
        'message': (c.onSurface, chat.peerBubble),
        'message time': (c.onSurfaceVariant, chat.peerBubble),
        for (final (where, back) in [
          ('page', c.surface),
          ('sidebar', c.surfaceContainerLow),
          ('field', c.surfaceContainer),
          ('banner', c.surfaceContainerHigh),
        ]) ...{
          '$where text': (c.onSurface, back),
          '$where second text': (c.onSurfaceVariant, back),
          '$where link': (c.primary, back),
          '$where error': (c.error, back),
        },
      };
      for (final MapEntry(key: what, value: (front, back)) in pairs.entries) {
        expect(contrast(front, back), greaterThanOrEqualTo(4.5), reason: what);
      }
      // What isn't text needs 3 to 1.
      expect(contrast(c.outline, c.surface), greaterThanOrEqualTo(3));
      expect(
        contrast(chat.online, c.surfaceContainerLow),
        greaterThanOrEqualTo(3),
      );
    });

    testWidgets('$name: everything fits a small phone with large text',
        (tester) async {
      final server = FakeMeowGram()
        ..addGroup(groupA, name: 'A holiday with a rather long name', unread: 120)
        ..messages.addAll([
          for (var i = 0; i < 6; i++) message(i, channel: groupA),
        ]);
      final app = await ChatApp.create(server: server);
      await app.pump(
        tester,
        size: const Size(320, 568),
        theme: theme,
        textScale: 2,
      );
      await tester.tap(find.byTooltip('Open chats'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('A holiday'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Members and settings'));
      await tester.pumpAndSettle();
      expect(find.text('Mute alerts'), findsOneWidget);
      await app.close(tester);
    });
  }

  testWidgets('messages in a row share one name, days are labelled',
      (tester) async {
    final now = DateTime.now();
    final noon = DateTime(now.year, now.month, now.day, 12).toUtc();
    final server = FakeMeowGram()
      ..messages.addAll([
        message(1, text: 'old', at: noon.subtract(const Duration(days: 1))),
        message(2, text: 'one', at: noon),
        message(3, text: 'two', at: noon.add(const Duration(minutes: 1))),
        message(4, text: 'much later', at: noon.add(const Duration(hours: 1))),
      ]);
    final app = await ChatApp.create(server: server);
    await app.pump(tester);
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('much later'), findsOneWidget);
    expect(find.text('@felix'), findsNWidgets(3));
    await app.close(tester);
  });

  testWidgets('only a lasting interruption is announced', (tester) async {
    var retries = 0;
    Future<void> show({required bool connected}) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ConnectionBanner(
                isConnected: connected,
                onRetry: () => retries++,
              ),
            ),
          ),
        );
    final words = find.textContaining('Not connected.');
    await show(connected: false);
    await tester.pump(const Duration(seconds: 1));
    await show(connected: true);
    await tester.pump(ConnectionBanner.patience);
    expect(words, findsNothing);

    await show(connected: false);
    await tester.pump(ConnectionBanner.patience);
    expect(words, findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(retries, 1);
    await show(connected: true);
    expect(words, findsNothing);
  });

  testWidgets('an iPhone’s notch and home indicator are kept free',
      (tester) async {
    late MediaQueryData seen;
    Future<void> pump(double keyboard) => tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(viewInsets: EdgeInsets.only(bottom: keyboard)),
            child: InsetMediaQuery(
              insets: () => const EdgeInsets.only(top: 59, bottom: 34),
              child: Builder(
                builder: (context) {
                  seen = MediaQuery.of(context);
                  return const SizedBox();
                },
              ),
            ),
          ),
        );
    await pump(0);
    expect(seen.padding, const EdgeInsets.only(top: 59, bottom: 34));
    await pump(300);
    expect(seen.padding, const EdgeInsets.only(top: 59));
  });
}
