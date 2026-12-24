// V15: what is kept on the device, for whom, and what happens to 2.0.0's cache.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/storage/account_store.dart';
import 'package:meowgram_client/src/storage/local_message_repository.dart';

import 'support/fake_meowgram.dart';

ChatMessage msg(int n, {String? channel, DateTime? at}) =>
    ChatMessage.fromJson(message(n, channel: channel, at: at));

const alice =
    AccountScope(server: 'https://a.example', issuer: 'https://i', sub: 'alice');
const bob =
    AccountScope(server: 'https://a.example', issuer: 'https://i', sub: 'bob');
const aliceElsewhere =
    AccountScope(server: 'https://b.example', issuer: 'https://i', sub: 'alice');

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('meowgram-cache');
    Hive.init(dir.path);
  });
  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<List<String?>> texts(AccountStore store, String? channel) async => [
        for (final m in await store.messages(channel).getCachedMessages())
          m.textContent,
      ];

  Future<Box<Map<dynamic, dynamic>>> legacyCache() async {
    final box =
        await Hive.openBox<Map<dynamic, dynamic>>(AccountStores.legacyBox);
    await box.putAll({
      for (final n in [2, 1])
        message(n)['id']: message(n)..remove('channel_id'),
      'local_9': {'text_content': 'x joined', 'type': 'system'},
    });
    return box;
  }

  test('each conversation, account and server is kept apart', () async {
    final store = AccountStores.open(alice);
    await store.messages(null).saveMessages([msg(1)]);
    await store.messages(groupA).saveMessages([msg(2, channel: groupA)]);

    expect(await texts(store, null), ['message 1']);
    expect(await texts(store, groupA), ['message 2']);
    expect(await texts(store, groupB), isEmpty);
    for (final other in [bob, aliceElsewhere]) {
      final otherStore = AccountStores.open(other);
      expect(await texts(otherStore, null), isEmpty);
      expect(await texts(otherStore, groupA), isEmpty);
    }
  });

  test('a message is only stored under its own conversation', () async {
    final store = AccountStores.open(alice);
    await store.messages(null).saveMessages([msg(1, channel: groupA)]);
    expect(await texts(store, null), isEmpty);
  });

  test('order is server time in UTC, then id; repeats are stored once', () async {
    final store = AccountStores.open(alice);
    final at = DateTime.utc(2026, 12, 1, 12);
    await store.messages(null).saveMessages([
      msg(3, at: at),
      msg(2, at: at),
      msg(2, at: at),
      msg(9, at: at.subtract(const Duration(seconds: 1))),
    ]);
    expect(await texts(store, null), ['message 9', 'message 2', 'message 3']);
  });

  test('survives a restart', () async {
    final store = AccountStores.open(alice);
    await store
        .messages(groupA)
        .savePage([msg(1, channel: groupA)], SyncCursor.of(msg(1)));
    await store.saveDraft(groupA, 'unsent');
    await store.saveConversations(const [
      Conversation(),
      Conversation(channelId: groupA, name: 'Trip', unreadCount: 4),
    ]);
    await Hive.close();
    Hive.init(dir.path);

    final again = AccountStores.open(alice);
    expect(await texts(again, groupA), ['message 1']);
    expect((await again.messages(groupA).getCursor())!.id, msg(1).id);
    expect(await again.draft(groupA), 'unsent');
    expect((await again.conversations()).last.unreadCount, 4);
  });

  test('2.0.0 cache of the restored session becomes the lounge', () async {
    final legacy = await legacyCache();
    final before = Map.of(legacy.toMap());

    final store = AccountStores.open(alice, ownsLegacyCache: true);
    expect(await texts(store, null), ['message 1', 'message 2']);
    expect((await store.messages(null).getCursor())!.id, msg(2).id);
    expect(await store.cachedGroups(), isEmpty);
    expect(legacy.toMap(), before, reason: 'an older app can still use it');

    // Only once, and never for someone else later.
    expect(
      await texts(AccountStores.open(bob, ownsLegacyCache: true), null),
      isEmpty,
    );
  });

  test('an interrupted import runs again without duplicates', () async {
    await legacyCache();
    await texts(AccountStores.open(alice, ownsLegacyCache: true), null);
    // As if the app had stopped before recording that it was done.
    await Hive.box<Object?>('meowgram_accounts_v2').delete('legacy_cache');
    final store = AccountStores.open(alice, ownsLegacyCache: true);
    expect(await texts(store, null), ['message 1', 'message 2']);
  });

  test('2.0.0 cache of unknown origin is never shown and stays as it was',
      () async {
    final legacy = await legacyCache();
    final before = Map.of(legacy.toMap());
    final store = AccountStores.open(alice);
    expect(await texts(store, null), isEmpty);
    // A later start restores the session; the old cache is still not hers.
    final later = AccountStores.open(alice, ownsLegacyCache: true);
    expect(await texts(later, null), isEmpty);
    await AccountStores.clearAll();
    expect(legacy.toMap(), before);
  });

  test('group messages never enter the 2.0.0 cache', () async {
    final legacy = await legacyCache();
    final store = AccountStores.open(alice, ownsLegacyCache: true);
    await store
        .messages(groupA)
        .savePage([msg(5, channel: groupA)], SyncCursor.of(msg(5)));
    await store.messages(null).saveMessages([msg(6)]);
    expect(legacy.length, 3);
  });

  test('sign-out deletes every account, and late writes do not return',
      () async {
    final legacy = await legacyCache();
    final store = AccountStores.open(alice, ownsLegacyCache: true);
    await store.messages(groupA).saveMessages([msg(1, channel: groupA)]);
    await store.saveDraft(groupA, 'unsent');
    await AccountStores.open(bob).saveDraft(null, 'other');

    await AccountStores.clearAll();
    await store.messages(groupA).saveMessages([msg(2, channel: groupA)]);
    await expectLater(
      store.messages(groupA).savePage([], SyncCursor.of(msg(2))),
      throwsStateError,
    );

    expect(legacy, isEmpty);
    for (final scope in [alice, bob]) {
      final fresh = AccountStores.open(scope);
      expect(await texts(fresh, groupA), isEmpty);
      expect(await texts(fresh, null), isEmpty);
      expect(await fresh.draft(groupA) + await fresh.draft(null), isEmpty);
    }
    expect(
      dir.listSync().where((f) => f.path.contains(alice.id)).length,
      lessThanOrEqualTo(2), // reopened just above
    );
  });

  test('losing a group removes its messages and cursor, not the draft',
      () async {
    final store = AccountStores.open(alice);
    for (final id in [groupA, groupB]) {
      await store
          .messages(id)
          .savePage([msg(1, channel: id)], SyncCursor.of(msg(1)));
    }
    await store.saveDraft(groupA, 'unsent');
    await store.dropGroup(groupA);
    expect(await store.cachedGroups(), {groupB});
    expect(await texts(store, groupA), isEmpty);
    expect(await store.messages(groupA).getCursor(), isNull);
    expect(await store.draft(groupA), 'unsent');
  });

  test('keeps the newest 2000 of a conversation and leaves others alone',
      () async {
    const max = LocalMessageRepository.maxCachedMessages;
    final store = AccountStore.memory();
    await store.messages(groupA).saveMessages([msg(0, channel: groupA)]);
    final all = [for (var n = 1; n <= max + 300; n++) msg(n)];
    await store.messages(null).savePage(all, SyncCursor.of(all.last));

    final kept = await store.messages(null).getCachedMessages();
    expect(kept, hasLength(max));
    expect(kept.first.textContent, 'message 301');
    expect(await texts(store, groupA), ['message 0']);
  });

  test('box names reveal neither account nor server', () {
    expect(alice.id, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect({alice.id, bob.id, aliceElsewhere.id}, hasLength(3));
  });
}
