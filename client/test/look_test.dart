// The look: readable colours, room for large text, iPhone edges, and how
// messages are grouped.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/platform/inset_media_query.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/theme/cats.dart';
import 'package:meowgram_client/src/widgets/cat.dart';
import 'package:meowgram_client/src/widgets/connection_banner.dart';
import 'package:meowgram_client/src/widgets/glass.dart';
import 'package:meowgram_client/src/widgets/message_bubble.dart';

import 'support/chat_app.dart';
import 'support/fake_meowgram.dart';

final glows = [
  for (final coat in Coat.values) (coat.name, coat.glow),
  for (final light in ChatLight.values)
    if (light.colors case (final a, final b)) ...[
      ('${light.name} top', a),
      ('${light.name} bottom', b),
    ],
];

/// The page where [glow] is strongest.
Color lit(ChatColors chat, ColorScheme colors, Color glow) =>
    Color.alphaBlend(chat.lit(colors, (glow, glow)).$1, colors.surface);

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
        'own message': (chat.onOwnBubble, chat.ownBubble),
        'lounge card': (chat.onLounge, chat.lounge),
        'lounge card, second line': (chat.onLoungeMuted, chat.lounge),
        'lounge badge': (chat.lounge, chat.onLounge),
        for (final coat in Coat.values)
          '${coat.name} message': (c.onSurface, coat.bubbleFor(c.brightness)),
        for (final (where, back) in [
          ('page', c.surface),
          ('sidebar', c.surfaceContainerLow),
          ('field', c.surfaceContainer),
          ('banner', c.surfaceContainerHigh),
          // Where the light behind a chat is strongest, bare and under glass.
          for (final (name, glow) in glows) ...[
            (name, lit(chat, c, glow)),
            ('$name card', Color.alphaBlend(chat.card, lit(chat, c, glow))),
            ('$name glass', Color.alphaBlend(chat.glass, lit(chat, c, glow))),
          ],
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
      for (final (name, glow) in glows) {
        expect(chat.lit(c, (glow, glow)).$1.a, greaterThan(0.2), reason: name);
      }
      // What isn't text needs 3 to 1.
      expect(contrast(c.outline, c.surface), greaterThanOrEqualTo(3));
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
      await tester.tap(find.byTooltip('Your account'));
      await tester.pumpAndSettle();
      expect(find.text('Sign out'), findsOneWidget);
      await tester.tapAt(const Offset(160, 10));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.textContaining('A holiday'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.textContaining('A holiday'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Members and settings'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Mute alerts'),
        100,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Mute alerts'), findsOneWidget);
      await app.close(tester);
    });
  }

  testWidgets('messages in a row share one name and pair of ears, days are labelled',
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
    expect(find.textContaining('felix · '), findsNWidgets(3));
    expect(
      find.descendant(
        of: find.byType(MessageBubble),
        matching: find.byType(CatEars),
      ),
      findsNWidgets(3),
    );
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

  testWidgets('an older Home Screen app keeps its white clock readable',
      (tester) async {
    Future<int> strips({
      required double top,
      required Brightness brightness,
      bool isWeb = true,
    }) async {
      await tester.pumpWidget(
        Theme(
          data: brightness == Brightness.dark ? AppTheme.dark : AppTheme.light,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: MediaQuery(
              data: MediaQueryData(viewPadding: EdgeInsets.only(top: top)),
              child: ClockStrip(isWeb: isWeb, child: const SizedBox()),
            ),
          ),
        ),
      );
      return find.byType(ColoredBox).evaluate().length;
    }

    expect(await strips(top: 59, brightness: Brightness.light), 1);
    expect(await strips(top: 59, brightness: Brightness.dark), 0);
    expect(await strips(top: 0, brightness: Brightness.light), 0);
    expect(
      await strips(top: 59, brightness: Brightness.light, isWeb: false),
      0,
    );
  });

  testWidgets('glass turns solid for people who ask for more contrast',
      (tester) async {
    Future<void> pump({required bool highContrast}) => tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: MediaQuery(
              data: MediaQueryData(highContrast: highContrast),
              child: const GlassPanel(radius: 20, child: SizedBox()),
            ),
          ),
        );
    await pump(highContrast: false);
    expect(find.byType(BackdropFilter), findsOneWidget);
    await pump(highContrast: true);
    expect(find.byType(BackdropFilter), findsNothing);
  });
}
