import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/screens/attach_screen.dart';
import 'package:meowgram_client/src/screens/media_viewer_screen.dart';
import 'package:meowgram_client/src/storage/thumbnail_cache.dart';
import 'package:meowgram_client/src/widgets/media_tile.dart';
import 'package:meowgram_client/src/widgets/sidebar.dart';

import 'support/chat_app.dart';
import 'support/fake_meowgram.dart';
import 'support/fakes.dart';

/// One transparent pixel.
final Uint8List png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

Uint8List ftyp(String brand) =>
    Uint8List.fromList([0, 0, 0, 24, ...latin1.encode('ftyp$brand')]);

XFile picked(Uint8List bytes) => XFile.fromData(
      bytes,
      path: '/not/on/disk',
      length: bytes.length,
      lastModified: DateTime.utc(2026),
    );

class FakePicker extends Fake implements ImagePicker {
  List<XFile> files = [];
  bool camera = false;

  @override
  bool supportsImageSource(ImageSource source) => camera;

  @override
  Future<List<XFile>> pickMultipleMedia({
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    int? limit,
    bool requestFullMetadata = true,
  }) async =>
      files;
}

ChatMessage photo(int n, {String? channel}) => ChatMessage.fromJson(
      message(n, channel: channel)
        ..['media'] = {'id': 'photo-$n', 'kind': 'image', 'caption': ''},
    );

void main() {
  late FakeMeowGram server;

  MediaService service({ThumbnailCache? thumbnails}) {
    final media = MediaService(
      tokenProvider: () => jwt({'sub': me.id}),
      client: server.client,
      thumbnails: thumbnails,
      retryUnit: Duration.zero,
    );
    addTearDown(media.dispose);
    return media;
  }

  setUp(() {
    server = FakeMeowGram()..hasMedia = true;
    mediaPicker = FakePicker();
  });

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

  test('a message keeps its photo through the cache', () {
    final m = photo(1, channel: groupA);
    expect(m.media!.isVideo, isFalse);
    expect(ChatMessage.fromJson(m.toJson()), m);
    expect(ChatMessage.fromJson(message(1)).media, isNull);
  });

  test('tells videos from photos by content', () async {
    for (final (bytes, isVideo) in [
      (png, false),
      (ftyp('heic'), false),
      (ftyp('mif1'), false),
      (ftyp('isom'), true),
      (ftyp('qt  '), true),
      (Uint8List(3), false),
    ]) {
      expect(await MediaService.looksLikeVideo(picked(bytes)), isVideo);
    }
    expect(fileExtension(ftyp('qt  ')), 'mov');
    expect(fileExtension(ftyp('heic')), 'heic');
    expect(fileExtension(png), 'png');
  });

  test('sharing waits in line, retries by itself, and posts once', () async {
    server.addGroup(groupA);
    final media = service();
    await media.refreshSettings();
    final posted = <ChatMessage>[];
    media.posted.listen(posted.add);
    server.mediaFailures.addAll([503, 409]);
    await media.share(picked(png), groupA, caption: ' Größe 🐟 ');
    await media.share(picked(png), null);
    await settle();
    expect(posted.map((m) => m.channelId), [groupA, null]);
    expect(posted.first.media!.caption, 'Größe 🐟');
    expect(server.uploads, 2);
    expect(media.outgoing(groupA), isEmpty);
    expect(server.files.values.first, png);
  });

  test('a lost answer does not post the photo twice', () async {
    final media = service();
    var lost = false;
    server.before = (r) async {
      if (r.method != 'POST' || lost) return;
      lost = true;
      // The server handled it, but the phone never heard back.
      await server.client.send(r).then((s) => s.stream.drain<void>());
      server.mediaFailures.add(503);
    };
    await media.share(picked(png), null);
    await settle();
    expect(server.uploads, 1);
    expect(server.messages, hasLength(1));
    expect(media.outgoing(null), isEmpty);
  });

  test('gives up visibly, and keeps the file for another try', () async {
    final media = service();
    server.offline = true;
    await media.share(picked(png), null);
    await settle();
    final failed = media.outgoing(null).single;
    expect(failed.state, OutgoingState.failed);
    expect(failed.error!.message, contains('offline'));
    server.offline = false;
    media.retry(failed);
    await settle();
    expect(media.outgoing(null), isEmpty);
    expect(server.uploads, 1);
  });

  test('does not repeat what cannot succeed', () async {
    final media = service();
    await media.refreshSettings();
    await media.share(picked(png), groupB); // not a member
    await media.share(picked(Uint8List(6000)), null); // too large
    await settle();
    expect(media.outgoing(groupB).single.error!.status, 403);
    expect(media.outgoing(null).single.error!.status, 413);
    expect(server.calls.where((c) => c.startsWith('POST')), hasLength(1));
    media.discard(media.outgoing(null).single);
    expect(media.outgoing(null), isEmpty);
  });

  test('waits for a picture that is still being prepared', () async {
    final m = photo(1);
    server.messages.add(m.toJson());
    server.files['photo-1'] = png;
    server.mediaFailures.addAll([503, 503]);
    expect(await service().picture(m, MediaForm.preview), png);
    expect(server.calls, hasLength(3));
  });

  test('thumbnails work offline, and leave with their group', () async {
    final cache = ThumbnailCache.memory();
    final inGroup = photo(1, channel: groupA);
    final inLounge = photo(2);
    for (final m in [inGroup, inLounge]) {
      server.messages.add(m.toJson());
      server.files[m.media!.id] = png;
    }
    server.addGroup(groupA);
    final online = service(thumbnails: cache);
    await online.picture(inGroup, MediaForm.thumbnail);
    await online.picture(inLounge, MediaForm.thumbnail);
    await settle();
    server.offline = true;
    final offline = service(thumbnails: cache);
    expect(await offline.picture(inGroup, MediaForm.thumbnail), png);
    await cache.dropGroup(groupA);
    expect(await cache.get(inGroup), isNull);
    expect(await cache.get(inLounge), png);
  });

  test('keeps only the newest thumbnails', () async {
    final cache = ThumbnailCache.memory();
    for (var n = ThumbnailCache.maxEntries + 1; n > 0; n--) {
      await cache.put(photo(n), png);
    }
    expect(await cache.get(photo(1)), isNull);
    expect(await cache.get(photo(ThumbnailCache.maxEntries)), png);
  });

  testWidgets('choose, caption, share, see, open', (tester) async {
    server.addGroup(groupA, name: 'Trip');
    (mediaPicker as FakePicker).files = [picked(png)];
    final app = await ChatApp.create(server: server);
    await app.pump(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Share photos or videos'));
    await tester.pumpAndSettle();
    expect(find.text('Share with Trip'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Our cat');
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(find.byType(MediaTile), findsOneWidget);
    expect(find.text('Our cat'), findsOneWidget);
    expect(find.textContaining('📷'), findsNothing);
    expect(server.messages.single['channel_id'], groupA);

    await tester.tap(find.byType(MediaTile));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.text('Our cat'), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('nothing is shared when the last look is closed', (tester) async {
    (mediaPicker as FakePicker)
      ..files = [picked(png), picked(ftyp('isom'))]
      ..camera = true;
    final app = await ChatApp.create(server: server);
    await app.pump(tester, size: const Size(390, 844));
    await tester.tap(find.byType(LoungeCard));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Share photos or videos'));
    await tester.pumpAndSettle();
    expect(find.text('Take a photo'), findsOneWidget);
    await tester.tap(find.text('Choose from library'));
    await tester.pumpAndSettle();
    expect(find.text('Share 2'), findsOneWidget);
    expect(find.text('Video'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(server.uploads, 0);
    await app.close(tester);
  });

  testWidgets('failures stay in view with a way out', (tester) async {
    server.mediaFailures.addAll([500, 500, 500]);
    (mediaPicker as FakePicker).files = [picked(png)];
    final app = await ChatApp.create(server: server);
    await app.pump(tester, size: const Size(320, 568));
    await tester.tap(find.byType(LoungeCard));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Share photos or videos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Not shared.'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Not shared.'), findsNothing);
    expect(find.byType(MediaTile), findsOneWidget);

    await app.close(tester);
  });

  testWidgets('no button where the server offers no sharing', (tester) async {
    server.hasMedia = false;
    final app = await ChatApp.create(server: server);
    await app.pump(tester);
    expect(find.byTooltip('Share photos or videos'), findsNothing);
    await app.close(tester);
  });

  testWidgets('says when a photo is gone', (tester) async {
    server.messages.add(photo(1).toJson());
    final app = await ChatApp.create(server: server);
    await app.pump(tester);
    expect(find.textContaining('Deleted from the photo library'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    await app.close(tester);
  });
}
