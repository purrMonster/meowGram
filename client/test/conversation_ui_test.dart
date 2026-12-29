// V17: the list, starting and changing groups, drafts, offline and removal.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/storage/account_store.dart';
import 'package:meowgram_client/src/widgets/message_bubble.dart';
import 'package:meowgram_client/src/widgets/sidebar.dart';

import 'support/chat_app.dart';
import 'support/fake_meowgram.dart';

/// What [text] says in the open chat, not in the list beside it.
Finder said(String text) => find.descendant(
      of: find.byType(MessageBubble),
      matching: find.text(text),
    );

Finder tile(String title) => find.widgetWithText(ConversationTile, title);

Future<void> openSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Members and settings'));
  await tester.pumpAndSettle();
}

Future<void> confirm(WidgetTester tester, String action) async {
  await tester.tap(find.widgetWithText(FilledButton, action));
  await tester.pumpAndSettle();
}

void main() {
  test('titles: name, else the others, bots marked', () {
    String title(List<Principal> members, {String? name, int? count}) =>
        Conversation(
          channelId: groupA,
          name: name,
          members: members,
          memberCount: count ?? members.length,
        ).title(me.id);
    expect(const Conversation().title(me.id), 'The lounge');
    expect(title([me, felix], name: 'Trip'), 'Trip');
    expect(title([me, felix]), 'felix');
    expect(title([me, kettle]), 'kettle · Bot');
    expect(title([me]), 'Just you');
    expect(title([me, felix, luna, kettle, felix, luna], count: 12),
        'felix, luna, kettle · Bot +8');
  });

  testWidgets('lounge first, then groups by latest activity', (tester) async {
    final app = await ChatApp.create();
    app.server
      ..addGroup(groupA, name: 'Older', activity: DateTime.utc(2026, 12, 1))
      ..addGroup(groupB, name: 'Newer', activity: DateTime.utc(2026, 12, 2));
    await app.pump(tester);
    expect(
      tester
          .widgetList<ConversationTile>(find.byType(ConversationTile))
          .map((t) => t.conversation.title(me.id)),
      ['Newer', 'Older'],
    );
    expect(
      tester.getTopLeft(find.byType(LoungeCard)).dy,
      lessThan(tester.getTopLeft(tile('Newer')).dy),
    );
    await app.close(tester);
  });

  testWidgets('switching uses one connection per conversation', (tester) async {
    final app = await ChatApp.create();
    app.server
      ..addGroup(groupA, name: 'Trip')
      ..messages.addAll([
        message(1, text: 'in the lounge'),
        message(2, channel: groupA, text: 'in the group'),
      ]);
    await app.pump(tester);
    expect(said('in the lounge'), findsOneWidget);
    final lounge = app.socket;

    await tester.tap(tile('Trip'));
    await tester.pumpAndSettle();
    expect(said('in the group'), findsOneWidget);
    expect(said('in the lounge'), findsNothing);
    expect(app.socket.channelId, groupA);
    expect(lounge.isDisposed, isTrue);

    await tester.enterText(find.byType(TextField), 'hello group');
    await tester.pump();
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();
    expect(app.socket.sent, ['hello group']);
    expect(lounge.sent, isEmpty);
    await app.close(tester);
  });

  testWidgets('a slow answer for the previous conversation is not shown',
      (tester) async {
    final app = await ChatApp.create();
    app.server
      ..addGroup(groupA, name: 'Trip')
      ..addGroup(groupB, name: 'Work')
      ..messages.add(message(1, channel: groupA, text: 'only for Trip'));
    await app.pump(tester);

    final gate = Completer<void>();
    app.server.before = (r) async {
      if (r.url.queryParameters['channel_id'] == groupA) await gate.future;
    };
    await app.store.dropGroup(groupA); // not in the cache yet
    await tester.tap(tile('Trip'));
    await tester.pump();
    await tester.tap(tile('Work'));
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();
    expect(said('only for Trip'), findsNothing);
    await app.close(tester);
  });

  testWidgets('a frame for another conversation is ignored', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester);
    app.socket
      ..emit(message(1, channel: groupA, text: 'stray'))
      ..emit(message(2, text: 'fine'));
    await tester.pumpAndSettle();
    expect(said('stray'), findsNothing);
    expect(said('fine'), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('starting a chat: search, bot label, no self', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester);
    await tester.tap(find.byTooltip('New chat'));
    await tester.pumpAndSettle();

    final search = find.widgetWithText(TextField, 'Find people and bots');
    await tester.enterText(search, 'whiskers');
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(find.textContaining('Nobody else found'), findsOneWidget);

    await tester.enterText(search, 'e');
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(find.widgetWithText(ListTile, 'kettle · Bot'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'felix'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start chat'));
    await tester.pumpAndSettle();

    expect(app.server.calls, contains('POST /api/conversations/start-chat'));
    expect(app.conversations.selected.channelId, groupA);
    expect(app.socket.channelId, groupA);
    expect(tile('felix'), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a name makes a new group', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester);
    await tester.tap(find.byTooltip('New chat'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Group name (optional)'), 'Trip');
    await tester.enterText(
        find.widgetWithText(TextField, 'Find people and bots'), 'luna');
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    await tester.tap(find.widgetWithText(ListTile, 'luna'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create group'));
    await tester.pumpAndSettle();
    expect(app.server.calls, contains('POST /api/conversations'));
    expect(tile('Trip'), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('rename, clear, add, remove and mute', (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip');
    await app.pump(tester);
    await tester.tap(tile('Trip'));
    await tester.pumpAndSettle();
    await openSettings(tester);

    final name = find.widgetWithText(TextField, 'Group name');
    await tester.enterText(name, 'Holiday');
    await tester.pump();
    await tester.tap(find.byTooltip('Save name'));
    await tester.pumpAndSettle();
    expect(app.conversations.selected.name, 'Holiday');

    await tester.enterText(name, '');
    await tester.pump();
    await tester.tap(find.byTooltip('Save name'));
    await tester.pumpAndSettle();
    expect(app.conversations.selected.title(me.id), 'felix');

    await tester.tap(find.text('Add someone'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'e');
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(find.widgetWithText(ListTile, 'felix'), findsNothing,
        reason: 'already a member');
    await tester.tap(find.widgetWithText(ListTile, 'kettle · Bot'));
    await tester.pumpAndSettle();
    expect(find.textContaining('everything already said'), findsOneWidget);
    await confirm(tester, 'Add');
    expect(app.server.readable[groupA]!.members, [me, felix, kettle]);

    // The bot shares felix's id; only the bot may go.
    await tester.tap(find.byTooltip('Remove kettle · Bot'));
    await tester.pumpAndSettle();
    await confirm(tester, 'Remove');
    expect(app.server.readable[groupA]!.members, [me, felix]);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(app.server.readable[groupA]!.muted, isTrue);
    expect(app.conversations.selected.muted, isTrue);
    await app.close(tester);
  });

  testWidgets('leaving removes the group and its messages', (tester) async {
    final app = await ChatApp.create();
    app.server
      ..addGroup(groupA, name: 'Trip')
      ..messages.add(message(1, channel: groupA));
    await app.pump(tester);
    await tester.tap(tile('Trip'));
    await tester.pumpAndSettle();
    await openSettings(tester);
    await tester.tap(find.text('Leave group'));
    await tester.pumpAndSettle();
    await confirm(tester, 'Leave');

    expect(app.conversations.selected.isLounge, isTrue);
    expect(tile('Trip'), findsNothing);
    expect(await app.store.cachedGroups(), isEmpty);
    await app.close(tester);
  });

  testWidgets('a refused change says so and changes nothing', (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip');
    await app.pump(tester);
    await tester.tap(tile('Trip'));
    await tester.pumpAndSettle();
    await openSettings(tester);
    app.server.offline = true;
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.textContaining('offline'), findsOneWidget);
    expect(app.conversations.selected.muted, isFalse);
    await app.close(tester);
  });

  testWidgets('drafts belong to their conversation', (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip');
    await app.pump(tester);
    await tester.enterText(find.byType(TextField), 'for the lounge');
    await tester.tap(tile('Trip'));
    await tester.pumpAndSettle();
    expect(find.text('for the lounge'), findsNothing);
    await tester.enterText(find.byType(TextField), 'for the trip');
    await tester.tap(find.byType(LoungeCard));
    await tester.pumpAndSettle();
    expect(find.text('for the lounge'), findsOneWidget);
    expect(find.text('for the trip'), findsNothing);
    await app.close(tester);
  });

  testWidgets('removed while reading: messages go, the draft can be saved',
      (tester) async {
    final app = await ChatApp.create();
    app.server
      ..addGroup(groupA, name: 'Trip')
      ..messages.add(message(1, channel: groupA, text: 'secret plan'));
    await app.pump(tester);
    await tester.tap(tile('Trip'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'my unsent words');
    final group = app.socket;

    app.server.removeMe(groupA);
    group.emitStatus(SocketStatus.forbidden);
    await tester.pumpAndSettle();

    expect(find.text('You’re no longer in this group'), findsOneWidget);
    expect(find.text('secret plan'), findsNothing);
    expect(find.text('my unsent words'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_upward_rounded), findsNothing);
    expect(tile('Trip'), findsNothing);
    expect(await app.store.cachedGroups(), isEmpty);
    expect(app.socket, same(group), reason: 'no fallback to the lounge');

    await tester.tap(find.text('Go to the lounge'));
    await tester.pumpAndSettle();
    expect(app.socket.channelId, isNull);
    expect(find.text('my unsent words'), findsNothing);
    expect(app.socket.sent + group.sent, isEmpty);
    await app.close(tester);
  });

  testWidgets('removed while the app was closed: nothing old is shown',
      (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip');
    await app.store
        .saveConversations(const [Conversation(), Conversation(channelId: groupA, name: 'Trip')]);
    await app.store.messages(groupA).saveMessages(
        [ChatMessage.fromJson(message(1, channel: groupA))]);
    app.server.removeMe(groupA);
    await app.pump(tester);
    expect(tile('Trip'), findsNothing);
    expect(await app.store.cachedGroups(), isEmpty);
    await app.close(tester);
  });

  testWidgets('removed and added straight back: reconnects', (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip');
    await app.pump(tester);
    await tester.tap(tile('Trip'));
    await tester.pumpAndSettle();
    final group = app.socket..emitStatus(SocketStatus.forbidden);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(group.connects, 2);
    expect(group.status, SocketStatus.connected);
    await app.close(tester);
  });

  testWidgets('offline start: list, messages and typing work, sending waits',
      (tester) async {
    final store = AccountStore.memory();
    await store.saveConversations(const [
      Conversation(),
      Conversation(channelId: groupA, name: 'Trip', unreadCount: 2),
    ]);
    await store.messages(groupA).saveMessages(
        [ChatMessage.fromJson(message(1, channel: groupA, text: 'cached'))]);
    final app = await ChatApp.create(store: store);
    app.server.offline = true;
    app.onConnect = null;
    await app.pump(tester);

    expect(find.textContaining('badges may be old'), findsOneWidget);
    await tester.tap(tile('Trip'));
    await tester.pumpAndSettle();
    expect(said('cached'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'later');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pump();
    expect(app.socket.sent, isEmpty);
    expect(find.text('later'), findsOneWidget);
    expect(await store.cachedGroups(), {groupA});
    await app.close(tester);
  });

  testWidgets('a server without groups still has a working lounge',
      (tester) async {
    final app = await ChatApp.create();
    app.server
      ..hasGroups = false
      ..messages.add(message(1, text: 'hello lounge'));
    await app.pump(tester);
    expect(said('hello lounge'), findsOneWidget);
    expect(find.byTooltip('New chat'), findsNothing);
    expect(find.byTooltip('Members and settings'), findsNothing);
    await app.close(tester);
  });

  testWidgets('phone with the keyboard open: no overflow', (tester) async {
    final app = await ChatApp.create();
    app.server
      ..addGroup(groupA, name: 'A rather long group name for a small phone')
      ..messages.addAll([for (var n = 1; n < 40; n++) message(n, channel: groupA)]);
    await app.pump(tester, size: const Size(320, 568));
    await tester.tap(find.byType(ConversationTile).last);
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pumpAndSettle();
    expect(said('message 39'), findsOneWidget);
    expect(tester.getBottomLeft(find.byType(TextField)).dy,
        lessThanOrEqualTo(568 - 260));
    await app.close(tester);
  });
}
