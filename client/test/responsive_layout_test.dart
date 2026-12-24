import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/screens/chat_screen.dart';
import 'package:meowgram_client/src/widgets/sidebar.dart';

import 'support/chat_app.dart';

void main() {
  testWidgets('800px and wider: list and chat side by side', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester, size: const Size(800, 800));

    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.text('CHATS'), findsOneWidget);
    expect(find.text('# general-lounge'), findsWidgets);
    expect(find.text('IN THE LOUNGE', skipOffstage: false), findsOneWidget);
    expect(find.byType(ChatScreen), findsOneWidget);
    expect(find.byIcon(Icons.menu_rounded), findsNothing);
    await app.close(tester);
  });

  testWidgets('narrower: chat only, with the list in a drawer', (tester) async {
    final app = await ChatApp.create();
    await app.pump(tester, size: const Size(799, 800));

    expect(find.byType(ChatScreen), findsOneWidget);
    expect(find.byType(Sidebar), findsNothing);

    await tester.tap(find.byIcon(Icons.menu_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.text('# general-lounge'), findsWidgets);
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
