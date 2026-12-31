import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/storage/thumbnail_cache.dart';

/// The forms in which the server hands out a photo or video.
enum MediaForm { thumbnail, preview, original, video }

/// A photo or video that could not be read or sent. [message] is safe to show.
class MediaException implements Exception {
  /// HTTP status, or 0 when the server could not be reached.
  final int status;
  const MediaException(this.status);

  /// Worth another try without the person changing anything.
  bool get isTemporary =>
      status == 0 || status == 409 || status == 429 || status >= 500;

  String get message => switch (status) {
        0 => 'You seem to be offline.',
        401 => 'Your session has expired. Try again in a moment.',
        403 => 'You’re not in this group any more.',
        404 => 'This is no longer available to you.',
        410 => 'Deleted from the photo library.',
        413 => 'This file is too large.',
        415 => 'This kind of file isn’t supported.',
        _ => 'The photo library isn’t answering. Try again in a moment.',
      };

  @override
  String toString() => 'MediaException($status)';
}

/// What the server accepts. Known only while photos and videos are switched on.
class MediaSettings {
  final String path;
  final int imageMaxBytes;
  final int videoMaxBytes;

  /// Where the key for the iPhone Shortcut is made. Null on older servers.
  final String? shareKeyPath;

  const MediaSettings({
    required this.path,
    required this.imageMaxBytes,
    required this.videoMaxBytes,
    this.shareKeyPath,
  });

  static MediaSettings? fromJson(Object? json) => switch (json) {
        {
          'path': final String path,
          'image_max_bytes': final int image,
          'video_max_bytes': final int video,
        }
            when path.startsWith('/') =>
          MediaSettings(
            path: path,
            imageMaxBytes: image,
            videoMaxBytes: video,
            shareKeyPath: switch (json['share_key_path']) {
              final String share when share.startsWith('/') => share,
              _ => null,
            },
          ),
        _ => null,
      };
}

enum OutgoingState { waiting, sending, failed }

/// A photo or video on its way out. It lives only as long as the app: until it
/// is posted, it is shown as unsent.
class OutgoingMedia {
  /// Repeated on every attempt, so the server never posts it twice.
  final String key;
  final String? channelId;
  final XFile file;
  final int size;
  final bool isVideo;
  final String caption;

  OutgoingState state = OutgoingState.waiting;

  /// From 0 to 1; null while the server is still storing the file.
  double? progress = 0;
  MediaException? error;
  Completer<void>? _abort;

  OutgoingMedia({
    required this.key,
    required this.channelId,
    required this.file,
    required this.size,
    required this.isVideo,
    required this.caption,
  });
}

/// Shares and reads photos and videos through the meowGram server.
class MediaService extends ChangeNotifier {
  static const int maxAttempts = 3;
  static const int _memoryLimit = 48 << 20;
  static const String _defaultPath = '/api/media';

  final http.Client _client;
  final String? Function() _token;
  final ThumbnailCache thumbnails;

  /// Shortened by tests.
  final Duration retryUnit;

  MediaService({
    required String? Function() tokenProvider,
    ThumbnailCache? thumbnails,
    http.Client? client,
    this.retryUnit = const Duration(seconds: 1),
  })  : _client = client ?? http.Client(),
        _token = tokenProvider,
        thumbnails = thumbnails ?? ThumbnailCache.memory();

  MediaSettings? _settings;
  String? _alertsPath;
  WebPushSettings? _webPush;
  bool _disposed = false;
  bool _sending = false;
  final List<OutgoingMedia> _outgoing = [];
  final _posted = StreamController<ChatMessage>.broadcast();
  final Map<String, Uint8List> _memory = {};
  final Map<String, Future<Uint8List>> _loading = {};
  int _memoryUsed = 0;

  /// Null while unknown, and when the server doesn't offer sharing.
  MediaSettings? get settings => _settings;

  /// Where people set up alerts in the ntfy app. Comes in the same answer as
  /// [settings]; null when the server doesn't offer them.
  String? get alertsPath => _alertsPath;

  /// Where browsers register for notifications, with the server's key. Null
  /// when the server doesn't send them (or is older than 3.1).
  WebPushSettings? get webPush => _webPush;

  /// The person's own photos and videos, once the server has posted them.
  Stream<ChatMessage> get posted => _posted.stream;

  List<OutgoingMedia> outgoing(String? channelId) =>
      [for (final o in _outgoing) if (o.channelId == channelId) o];

  /// Asks the server what it offers. Keeps the last answer if it can't.
  Future<void> refreshSettings() async {
    try {
      final response = await _client
          .get(AppConfig.clientConfigUri)
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200 || _disposed) return;
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is! Map) return;
      _settings = MediaSettings.fromJson(body['media']);
      final alerts = body['alerts_path'];
      _alertsPath =
          alerts is String && alerts.startsWith('/') ? alerts : null;
      _webPush = WebPushSettings.fromJson(body['web_push']);
      notifyListeners();
    } catch (_) {
      // Offline: sharing needs the server anyway.
    }
  }

  Uri _uri([List<String> segments = const []]) =>
      Uri.parse('${AppConfig.apiBaseUrl}/').resolve(
        [_settings?.path ?? _defaultPath, ...segments].join('/'),
      );

  Map<String, String> get headers =>
      {'Authorization': 'Bearer ${_token() ?? ''}'};

  Uri mediaUri(MessageMedia media, MediaForm form) =>
      _uri([Uri.encodeComponent(media.id), form.name]);

  // ---------------------------------------------------------------- Reading --

  /// What is already in memory, to avoid an empty first frame.
  Uint8List? peek(MessageMedia media, MediaForm form) =>
      _memory['${media.id}/${form.name}'];

  /// A picture, from this device if possible. Right after sharing, the server
  /// may still be preparing it: that is waited for.
  Future<Uint8List> picture(ChatMessage message, MediaForm form) {
    final key = '${message.media!.id}/${form.name}';
    final known = _memory[key];
    if (known != null) return Future.value(known);
    return _loading[key] ??= _picture(message, form, key).whenComplete(() {
      _loading.remove(key);
    });
  }

  Future<Uint8List> _picture(
    ChatMessage message,
    MediaForm form,
    String key,
  ) async {
    final small = form == MediaForm.thumbnail;
    var bytes = small ? await thumbnails.get(message) : null;
    if (bytes == null) {
      bytes = await _fetchWhenReady(message.media!, form);
      if (small) unawaited(thumbnails.put(message, bytes));
    }
    _remember(key, bytes);
    return bytes;
  }

  void _remember(String key, Uint8List bytes) {
    _memory[key] = bytes;
    _memoryUsed += bytes.length;
    while (_memoryUsed > _memoryLimit && _memory.length > 1) {
      _memoryUsed -= _memory.remove(_memory.keys.first)!.length;
    }
  }

  Future<Uint8List> _fetchWhenReady(MessageMedia media, MediaForm form) async {
    for (var attempt = 1;; attempt++) {
      try {
        return await download(media, form);
      } on MediaException catch (e) {
        // 2, 4, 6, … seconds: close to two minutes in all.
        if (_disposed || e.status != 503 || attempt == 10) rethrow;
        await Future<void>.delayed(retryUnit * 2 * attempt);
        if (_disposed) rethrow;
      }
    }
  }

  /// Reads the whole file into memory.
  Future<Uint8List> download(
    MessageMedia media,
    MediaForm form, {
    void Function(double progress)? onProgress,
  }) async {
    final request = http.Request('GET', mediaUri(media, form))
      ..headers.addAll(headers);
    try {
      final response =
          await _client.send(request).timeout(const Duration(seconds: 70));
      if (response.statusCode != 200) {
        unawaited(response.stream.drain<void>().catchError((Object _) {}));
        throw MediaException(response.statusCode);
      }
      final bytes = BytesBuilder(copy: false);
      final chunks = StreamIterator(response.stream);
      try {
        while (await chunks.moveNext().timeout(const Duration(seconds: 40))) {
          bytes.add(chunks.current);
          final total = response.contentLength ?? 0;
          if (total > 0) onProgress?.call(min(1, bytes.length / total));
        }
      } finally {
        unawaited(chunks.cancel());
      }
      final expected = response.contentLength;
      if (expected != null && bytes.length < expected) {
        throw const MediaException(0);
      }
      return bytes.takeBytes();
    } on MediaException {
      rethrow;
    } catch (_) {
      throw const MediaException(0);
    }
  }

  // ---------------------------------------------------------------- Sharing --

  /// Looks at the first bytes: names and types are missing on some platforms.
  static Future<bool> looksLikeVideo(XFile file) async {
    if (await file.length() < 12) return false;
    final head = <int>[];
    await for (final chunk in file.openRead(0, 12)) {
      head.addAll(chunk);
      if (head.length >= 12) break;
    }
    if (latin1.decode(head.sublist(4, 8)) != 'ftyp') return false;
    final brand = latin1.decode(head.sublist(8, 12));
    return !RegExp('^(hei|hev|mif1|msf1|avi)').hasMatch(brand);
  }

  /// Queues a file. [caption] goes with it. Throws if it can't be read.
  Future<void> share(XFile file, String? channelId, {String caption = ''}) async {
    final outgoing = OutgoingMedia(
      key: _uuid(),
      channelId: channelId,
      file: file,
      size: await file.length(),
      isVideo: await looksLikeVideo(file),
      caption: caption.trim(),
    );
    if (_disposed) return;
    final limit =
        outgoing.isVideo ? _settings?.videoMaxBytes : _settings?.imageMaxBytes;
    if (limit != null && outgoing.size > limit) {
      outgoing
        ..state = OutgoingState.failed
        ..error = const MediaException(413);
    }
    _outgoing.add(outgoing);
    notifyListeners();
    unawaited(_sendNext());
  }

  void retry(OutgoingMedia outgoing) {
    outgoing
      ..state = OutgoingState.waiting
      ..progress = 0
      ..error = null;
    notifyListeners();
    unawaited(_sendNext());
  }

  /// Stops and forgets it. If the server had just finished, it may still appear.
  void discard(OutgoingMedia outgoing) {
    _outgoing.remove(outgoing);
    _stop(outgoing);
    notifyListeners();
  }

  static void _stop(OutgoingMedia outgoing) {
    final abort = outgoing._abort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  /// One at a time, so they arrive in the order they were chosen.
  Future<void> _sendNext() async {
    if (_sending) return;
    _sending = true;
    try {
      while (!_disposed) {
        final next = _outgoing
            .where((o) => o.state == OutgoingState.waiting)
            .firstOrNull;
        if (next == null) return;
        await _send(next);
      }
    } finally {
      _sending = false;
    }
  }

  Future<void> _send(OutgoingMedia outgoing) async {
    bool current() => !_disposed && _outgoing.contains(outgoing);
    outgoing.state = OutgoingState.sending;
    for (var attempt = 1; current(); attempt++) {
      try {
        final message = await _attempt(outgoing);
        _outgoing.remove(outgoing);
        if (_disposed) return;
        _posted.add(message);
        notifyListeners();
        return;
      } on MediaException catch (e) {
        if (!current()) return;
        if (!e.isTemporary || attempt == maxAttempts) {
          outgoing
            ..state = OutgoingState.failed
            ..error = e;
          notifyListeners();
          return;
        }
        await Future<void>.delayed(retryUnit * 5 * attempt);
      }
    }
  }

  Future<ChatMessage> _attempt(OutgoingMedia outgoing) async {
    final abort = outgoing._abort = Completer<void>();
    // Without this, a dead connection would look like a slow one forever.
    Timer? stalled;
    void expect(Duration wait) {
      stalled?.cancel();
      stalled = Timer(wait, () => _stop(outgoing));
    }

    var sent = 0;
    var shown = 0.0;
    outgoing.progress = 0;
    final body = outgoing.file.openRead().map((chunk) {
      sent += chunk.length;
      final done = sent >= outgoing.size;
      expect(Duration(seconds: done ? 150 : 60));
      outgoing.progress = done ? null : sent / outgoing.size;
      if (!_disposed && (done || sent / outgoing.size - shown > 0.01)) {
        shown = sent / outgoing.size;
        notifyListeners();
      }
      return chunk;
    });
    final request = http.AbortableMultipartRequest(
      'POST',
      _uri(),
      abortTrigger: abort.future,
    )
      ..headers.addAll(headers)
      ..fields['upload_key'] = outgoing.key
      ..files.add(
        http.MultipartFile('file', body, outgoing.size, filename: 'file'),
      );
    if (outgoing.channelId != null) {
      request.fields['channel_id'] = outgoing.channelId!;
    }
    if (outgoing.caption.isNotEmpty) {
      request.fields['caption'] = outgoing.caption;
    }
    try {
      final taken = await outgoing.file.lastModified();
      request.fields['created_at'] = taken.toUtc().toIso8601String();
    } catch (_) {
      // Unknown on some platforms; the server then uses the current time.
    }
    expect(const Duration(seconds: 60));
    try {
      final response =
          await http.Response.fromStream(await _client.send(request));
      if (response.statusCode != 201) {
        throw MediaException(response.statusCode);
      }
      return ChatMessage.fromJson(
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
      );
    } on MediaException {
      rethrow;
    } catch (_) {
      throw const MediaException(0);
    } finally {
      stalled?.cancel();
    }
  }

  static String _uuid() {
    final random = Random.secure();
    final b = List<int>.generate(16, (_) => random.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final hex = [for (final v in b) v.toRadixString(16).padLeft(2, '0')].join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  @override
  void dispose() {
    _disposed = true;
    _outgoing.forEach(_stop);
    _posted.close();
    _client.close();
    super.dispose();
  }
}


/// The server's `web_push` settings.
@immutable
class WebPushSettings {
  final String path;

  /// The server's public VAPID key, base64url.
  final String key;

  const WebPushSettings({required this.path, required this.key});

  static WebPushSettings? fromJson(Object? json) {
    if (json case {'path': final String path, 'key': final String key}
        when path.startsWith('/') &&
            RegExp(r'^[A-Za-z0-9_-]{80,100}={0,2}$').hasMatch(key)) {
      return WebPushSettings(path: path, key: key);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is WebPushSettings && other.path == path && other.key == key;

  @override
  int get hashCode => Object.hash(path, key);
}
