import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/screens/chat_screen.dart';
import 'package:meowgram_client/src/widgets/sidebar.dart';

import 'support/chat_app.dart';
import 'support/fake_meowgram.dart';

void main() {
  testWidgets('800px and wider: list and chat side by side', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester, size: const Size(800, 800));

    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.text('Chats'), findsOneWidget);
    expect(find.text('The lounge'), findsNWidgets(2), reason: 'card and bar');
    expect(find.byType(ChatScreen), findsOneWidget);
    expect(find.byTooltip('Back to chats'), findsNothing);
    expect(
      tester.getTopLeft(find.byType(TextField)).dx,
      greaterThan(tester.getTopRight(find.byType(Sidebar)).dx),
    );
    await app.close(tester);
  });

  testWidgets('narrower: the list first, a chat opens over it and goes back',
      (tester) async {
    final app = await ChatApp.create();
    app.server.messages.add(message(1, text: 'hello lounge'));
    await app.pump(tester, size: const Size(799, 800));

    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byType(ChatScreen), findsNothing);
    expect(app.server.read, isEmpty, reason: 'a list is not reading');

    await tester.tap(find.byType(LoungeCard));
    await tester.pumpAndSettle();
    expect(find.byType(ChatScreen), findsOneWidget);
    expect(find.byType(Sidebar), findsNothing);
    expect(app.server.read[null], message(1)['id']);

    await tester.tap(find.byTooltip('Back to chats'));
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byType(ChatScreen), findsNothing);
    expect(app.sockets, hasLength(1), reason: 'still connected');

    // The device's own back button does the same.
    await tester.tap(find.byType(LoungeCard));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byType(ChatScreen), findsNothing);
    await app.close(tester);
  });

  testWidgets('resizing keeps the connection and the unsent text', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester);
    await tester.enterText(find.byType(TextField), 'half a though');

    tester.view.physicalSize = const Size(400, 800);
    await tester.pumpAndSettle();

    expect(find.text('half a though'), findsOneWidget);
    expect(app.sockets, hasLength(1));
    expect(app.socket.isDisposed, isFalse);
    await app.close(tester);
  });
}
