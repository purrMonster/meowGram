// V18: the server counts; the app only reports what was really on screen.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/widgets/sidebar.dart';

import 'support/chat_app.dart';
import 'support/fake_meowgram.dart';

Finder badge(String title, String count) => find.descendant(
      of: find.widgetWithText(ConversationTile, title),
      matching: find.text(count),
    );

Future<void> lifecycle(WidgetTester tester, List<AppLifecycleState> states) async {
  for (final state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await tester.pumpAndSettle();
}

const toBackground = [
  AppLifecycleState.inactive,
  AppLifecycleState.hidden,
  AppLifecycleState.paused,
];
const toForeground = [
  AppLifecycleState.hidden,
  AppLifecycleState.inactive,
  AppLifecycleState.resumed,
];

void main() {
  testWidgets('shows the server count until the group is opened', (tester) async {
    final app = await ChatApp.create();
    app.server
      ..addGroup(groupA, name: 'Trip', unread: 150)
      ..messages.add(message(1, channel: groupA));
    await app.pump(tester);
    expect(badge('Trip', '99+'), findsOneWidget);
    expect(app.server.read, isNot(contains(groupA)),
        reason: 'downloading is not reading');

    await tester.tap(find.widgetWithText(ConversationTile, 'Trip'));
    await tester.pumpAndSettle();
    expect(app.server.read[groupA], message(1)['id']);
    expect(badge('Trip', '99+'), findsNothing);
    await app.close(tester);
  });

  testWidgets('replayed history does not change a count', (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip', unread: 3);
    app.server.messages
        .addAll([for (var n = 1; n < 9; n++) message(n, channel: groupA)]);
    await app.pump(tester);
    await app.conversations.refresh();
    await tester.pumpAndSettle();
    expect(badge('Trip', '3'), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('new messages elsewhere appear within the poll', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester, size: const Size(400, 800));
    app.server.addGroup(groupA, name: 'Trip', unread: 2);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(badge('Trip', '2'), findsOneWidget);

    // In another chat, the button back to the list counts them.
    await tester.tap(find.byType(LoungeCard));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byTooltip('Back to chats'),
        matching: find.text('2'),
      ),
      findsOneWidget,
    );
    await app.close(tester);
  });

  testWidgets('muted: marked in the list, still counted, not on the back button',
      (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip', unread: 5, muted: true);
    await app.pump(tester);
    expect(badge('Trip', '5'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Muted')), findsOneWidget);
    expect(app.conversations.unreadElsewhere, 0);
    await app.close(tester);
  });

  testWidgets('nothing is read in the background', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester);
    await lifecycle(tester, toBackground);
    app.socket.emit(message(1));
    await tester.pumpAndSettle();
    expect(app.server.read, isEmpty);

    await lifecycle(tester, toForeground);
    expect(app.server.read[null], message(1)['id']);
    await app.close(tester);
  });

  testWidgets('nothing is read while scrolled up to older messages',
      (tester) async {
    final app = await ChatApp.create();
    app.server.messages.addAll([for (var n = 1; n <= 80; n++) message(n)]);
    await app.pump(tester);
    expect(app.server.read[null], message(80)['id']);

    await tester.drag(find.text('message 78'), const Offset(0, 500));
    await tester.pumpAndSettle();
    app.socket.emit(message(81));
    await tester.pumpAndSettle();
    expect(app.server.read[null], message(80)['id']);

    await tester.drag(find.byType(ListView).first, const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(app.server.read[null], message(81)['id']);
    await app.close(tester);
  });

  testWidgets('a failed read report is sent again', (tester) async {
    final app = await ChatApp.create();
    app.server.messages.add(message(1));
    app.server.before = (r) async =>
        app.server.offline = r.url.path.endsWith('/read');
    await app.pump(tester);
    expect(app.server.read, isEmpty);
    app.server.before = null;
    app.server.offline = false;
    await lifecycle(tester, [...toBackground, ...toForeground]);
    expect(app.server.read[null], message(1)['id']);
    await app.close(tester);
  });

  testWidgets('offline badges are marked as old', (tester) async {
    final app = await ChatApp.create();
    app.server.addGroup(groupA, name: 'Trip', unread: 2);
    await app.pump(tester);
    app.server.offline = true;
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(badge('Trip', '2'), findsOneWidget);
    expect(find.textContaining('badges may be old'), findsOneWidget);
    await app.close(tester);
  });
}
