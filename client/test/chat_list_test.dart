// The list of chats: last messages, whose cat is whose, and the light.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/storage/account_store.dart';
import 'package:meowgram_client/src/theme/cats.dart';
import 'package:meowgram_client/src/util/dates.dart';
import 'package:meowgram_client/src/widgets/glass.dart';
import 'package:meowgram_client/src/widgets/message_bubble.dart';
import 'package:meowgram_client/src/widgets/sidebar.dart';

import 'support/chat_app.dart';
import 'support/fake_meowgram.dart';

const phone = Size(390, 844);

Finder inTile(String title, String text) => find.descendant(
      of: find.widgetWithText(ConversationTile, title),
      matching: find.text(text),
    );

Finder inLounge(String text) =>
    find.descendant(of: find.byType(LoungeCard), matching: find.text(text));

void main() {
  testWidgets('shows the newest message of every chat', (tester) async {
    final app = await ChatApp.create();
    app.server
      ..addGroup(groupA, name: 'Trip', members: const [me, felix, luna])
      ..addGroup(groupB, members: const [me, luna])
      ..messages.addAll([
        message(1, text: 'first'),
        message(2, text: 'hello\nlounge'),
        message(3, channel: groupA, text: 'older'),
        message(4, channel: groupA, text: 'see you there'),
        message(5, channel: groupB, sender: me.id, text: 'on my way'),
      ]);
    await app.pump(tester, size: phone);
    expect(inLounge('felix: hello lounge'), findsOneWidget);
    expect(inTile('Trip', 'felix: see you there'), findsOneWidget);
    expect(inTile('luna', 'You: on my way'), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a message that arrives while the list is open shows up unread',
      (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester, size: phone);
    app.server.calls.clear();
    app.socket.emit(message(1, text: 'anyone home?'));
    await tester.pumpAndSettle();
    expect(inLounge('felix: anyone home?'), findsOneWidget);
    expect(app.server.calls, contains('GET /api/conversations'),
        reason: 'for its unread count');
    expect(app.server.read, isEmpty);
    await app.close(tester);
  });

  testWidgets('last messages are there offline', (tester) async {
    final store = AccountStore.memory();
    await store.messages(null).saveMessages(
        [ChatMessage.fromJson(message(1, text: 'from the cache'))]);
    final app = await ChatApp.create(store: store);
    app.server.offline = true;
    app.onConnect = null;
    await app.pump(tester, size: phone);
    expect(inLounge('felix: from the cache'), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('leaving a group on a phone goes back to the list',
      (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip');
    await app.pump(tester, size: phone);
    await tester.tap(find.widgetWithText(ConversationTile, 'Trip'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Members and settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Leave group'));
    await tester.tap(find.text('Leave group'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Leave'));
    await tester.pumpAndSettle();
    expect(find.byType(LoungeCard), findsOneWidget);
    expect(find.widgetWithText(ConversationTile, 'Trip'), findsNothing);
    await app.close(tester);
  });

  testWidgets('a new chat opens on a phone', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester, size: phone);
    await tester.tap(find.byTooltip('New chat'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Find people and bots'), 'felix');
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    await tester.tap(find.widgetWithText(ListTile, 'felix'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start chat'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Back to chats'), findsOneWidget);
    expect(find.text('Private chat'), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a chat of two shows no names', (tester) async {
    final app = await ChatApp.create();
    app.server
      ..addGroup(groupA, members: const [me, felix])
      ..messages.add(message(1, channel: groupA, text: 'just us'));
    await app.pump(tester);
    await tester.tap(find.byType(ConversationTile));
    await tester.pumpAndSettle();
    expect(find.byType(MessageBubble), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(MessageBubble),
        matching: find.textContaining('felix'),
      ),
      findsNothing,
    );
    await app.close(tester);
  });

  testWidgets('the light is chosen per chat and kept on the device',
      (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip');
    await app.pump(tester, size: phone);
    await tester.tap(find.widgetWithText(ConversationTile, 'Trip'));
    await tester.pumpAndSettle();
    (Color, Color) light() =>
        tester.widget<AmbientLight>(find.byType(AmbientLight)).colors;
    final cats = app.conversations.coats.of(felix).glow;
    expect(light(), (cats, cats));

    await tester.tap(find.byTooltip('Members and settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Teal'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(light(), ChatLight.teal.colors);
    expect(await app.store.lights(), {groupA: 'teal'});
    expect(app.conversations.lightOf(null), ChatLight.cats);

    await app.store.dropGroup(groupA);
    expect(await app.store.lights(), isEmpty);
    await app.close(tester);
  });

  group('coats', () {
    Principal person(int n) => Principal(kind: 'human', id: 'sub-$n');

    test('a household has no two alike, in whatever order they are met', () {
      final cats = [for (var n = 0; n < Coat.people.length; n++) person(n)];
      final one = CoatBook()..meet(cats);
      expect({for (final cat in cats) one.of(cat)}, Coat.people.toSet());

      final other = CoatBook();
      for (final cat in cats.reversed) {
        other.meet([cat]);
      }
      for (final cat in cats) {
        expect(other.of(cat), one.of(cat));
      }
    });

    test('more people than coats still all get one', () {
      final cats = [for (var n = 0; n < 30; n++) person(n)];
      final book = CoatBook()..meet(cats);
      expect(cats.map(book.of), everyElement(isIn(Coat.people)));
      expect(book.meet(cats), isFalse, reason: 'nobody new');
    });

    test('bots look like their names', () {
      Coat bot(String label) =>
          Coat.of(Principal(kind: 'bot', id: 'x', label: label));
      expect(bot('toyger'), Coat.toyger);
      expect(bot('Chartreux'), Coat.chartreux);
      expect(bot('bengal'), Coat.bengal);
      expect(Coat.bots, contains(bot('kettle')));
    });
  });

  test('times read the way people say them', () {
    final now = DateTime.now();
    DateTime ago(int days) =>
        DateTime(now.year, now.month, now.day - days, 9, 5);
    expect(ago(0).shortLabel, matches(RegExp(r'^9:05\sAM$')));
    expect(ago(1).shortLabel, 'Yesterday');
    expect(ago(3).shortLabel, endsWith('day'));
    expect(ago(400).shortLabel, contains('${ago(400).year}'));
    expect(ago(0).dayLabel, 'Today');
    expect(ago(1).dayLabel, 'Yesterday');
  });
}
