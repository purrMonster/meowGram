// V16: catch-up never skips a message, whatever fails in between.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meowgram_client/src/bloc/chat_bloc.dart';
import 'package:meowgram_client/src/services/conversations_controller.dart';
import 'package:meowgram_client/src/services/sync_service.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/storage/account_store.dart';
import 'package:meowgram_client/src/storage/local_message_repository.dart';

import 'support/fake_meowgram.dart';

/// Fails while [broken].
class FlakyRepository implements LocalMessageRepository {
  FlakyRepository(this.inner);
  final LocalMessageRepository inner;
  bool broken = false;

  @override
  Future<void> savePage(List<ChatMessage> messages, SyncCursor cursor) async {
    if (broken) throw StateError('disk full');
    await inner.savePage(messages, cursor);
  }

  @override
  Future<List<ChatMessage>> getCachedMessages() => inner.getCachedMessages();
  @override
  Future<SyncCursor?> getCursor() => inner.getCursor();
  @override
  Future<void> saveMessages(List<ChatMessage> m) => inner.saveMessages(m);
}

void main() {
  late FakeMeowGram server;
  late AccountStore store;

  setUp(() {
    server = FakeMeowGram()..addGroup(groupA)..addGroup(groupB);
    store = AccountStore.memory();
  });

  SyncService syncFor(String? channel, {LocalMessageRepository? repo}) =>
      SyncService(
        localRepo: repo ?? store.messages(channel),
        channelId: channel,
        httpClient: server.client,
        accessToken: 't',
      );

  Future<int> cached(String? channel) async =>
      (await store.messages(channel).getCachedMessages()).length;

  test('conversations have separate cursors', () async {
    server.messages.addAll([
      message(1, channel: groupA),
      message(9, channel: groupB),
      message(5),
    ]);
    await syncFor(groupB).sync();
    expect((await store.messages(groupB).getCursor())!.id, endsWith('9'));
    expect(await store.messages(groupA).getCursor(), isNull);

    // B being further along hides nothing in A or the lounge.
    expect(await syncFor(groupA).sync(), hasLength(1));
    expect(await syncFor(null).sync(), hasLength(1));
  });

  test('1201 messages in the same instant arrive once each', () async {
    final at = DateTime.utc(2026, 12, 1);
    server.messages.addAll([
      for (var n = 1; n <= 1201; n++) message(n, channel: groupA, at: at),
      for (var n = 2000; n <= 2600; n++) message(n, channel: groupB, at: at),
    ]);
    final got = await syncFor(groupA).sync();
    expect(got!.map((m) => m.id).toSet(), hasLength(1201));
    expect(got, hasLength(1201));
    expect(got.every((m) => m.channelId == groupA), isTrue);
  });

  test('a failure on a later page resumes there', () async {
    server.messages
        .addAll([for (var n = 1; n <= 700; n++) message(n, channel: groupA)]);
    var requests = 0;
    server.before = (_) async => server.offline = ++requests == 2;
    expect(await syncFor(groupA).sync(), isNull);
    expect(await cached(groupA), 500);

    // One more than the missing 200: each run looks back over the last seconds.
    expect(await syncFor(groupA).sync(), hasLength(201));
    expect(await cached(groupA), 700);
  });

  test('a page that could not be stored is fetched again', () async {
    server.messages.add(message(1, channel: groupA));
    final repo = FlakyRepository(store.messages(groupA))..broken = true;
    expect(await syncFor(groupA, repo: repo).sync(), isNull);
    expect(await repo.getCursor(), isNull);

    repo.broken = false;
    expect(await syncFor(groupA, repo: repo).sync(), hasLength(1));
  });

  test('live and history messages cannot hide a gap', () async {
    final repo = store.messages(groupA);
    final first = ChatMessage.fromJson(message(1, channel: groupA));
    await repo.savePage([first], SyncCursor.of(first));
    server.messages.addAll(
        [for (var n = 1; n <= 100; n++) message(n, channel: groupA)]);

    final socket = FakeSocket(channelId: groupA, onConnect: null);
    final bloc = ChatBloc(
      socketService: socket,
      localRepo: repo,
      syncService: SyncService(
        socketService: socket,
        localRepo: repo,
        channelId: groupA,
        httpClient: server.client,
      ),
      notifier: (_) async {},
    )..add(const ChatInitializeRequested(accessToken: 't'));
    await pumpEventQueue();
    // The burst holds only the newest 50.
    for (var n = 51; n <= 100; n++) {
      socket.emit(message(n, channel: groupA), type: 'history');
    }
    await pumpEventQueue();
    expect(bloc.state.messages, hasLength(51));

    socket.emitStatus(SocketStatus.connected);
    await pumpEventQueue();
    expect(bloc.state.messages.map((m) => m.textContent),
        [for (var n = 1; n <= 100; n++) 'message $n']);
    await bloc.close();
  });

  test('a message that was committed late is still picked up', () async {
    server.messages.add(message(10, channel: groupA));
    await syncFor(groupA).sync();
    final cursor = (await store.messages(groupA).getCursor())!;
    server.messages.add(message(
      11,
      channel: groupA,
      at: cursor.createdAt.subtract(const Duration(seconds: 2)),
    ));
    await syncFor(groupA).sync();
    expect(await cached(groupA), 2);
  });

  test('someone new to a group gets its earlier messages', () async {
    server.messages.addAll([message(1, channel: groupA), message(50)]);
    server.removeMe(groupA);
    final controller = ConversationsController(
      store: store,
      tokenProvider: () => 't',
      client: server.client,
    );
    await controller.start();
    await pumpEventQueue();
    expect(await cached(groupA), 0);

    server.addGroup(groupA);
    await controller.refresh();
    await pumpEventQueue();
    expect(await cached(groupA), 1);
    controller.dispose();
  });

  test('a refusal is reported and never retried as the lounge', () async {
    server.messages.add(message(1));
    server.removeMe(groupA);
    final asked = <Uri>[];
    var refused = 0;
    final sync = SyncService(
      localRepo: store.messages(groupA),
      channelId: groupA,
      httpClient: MockClient((r) async {
        asked.add(r.url);
        return http.Response('{}', 403);
      }),
    )..onForbidden = () => refused++;
    expect(await sync.sync(), isNull);
    expect(refused, 1);
    expect(asked.single.queryParameters['channel_id'], groupA);
  });

  test('nothing is stored after it was closed', () async {
    server.messages.add(message(1, channel: groupA));
    final gate = Completer<void>();
    server.before = (_) => gate.future;
    final sync = syncFor(groupA);
    final result = sync.sync();
    await pumpEventQueue();
    sync.dispose();
    gate.complete();
    expect(await result, isNull);
    expect(await cached(groupA), 0);
  });
}
