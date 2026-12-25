import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:meowgram_client/src/models/chat_message.dart';

/// Keeps the thumbnails of recent photos and videos, so the timeline looks the
/// same offline. Losing one only means fetching it again, so failures are quiet.
class ThumbnailCache {
  /// At 10–30 KB each, a few megabytes.
  static const int maxEntries = 400;

  final Future<LazyBox<Object?>> Function()? _open;
  final Map<String, Uint8List> _memory = {};

  /// Opened when first needed.
  ThumbnailCache(Future<LazyBox<Object?>> Function() open) : _open = open;

  ThumbnailCache.memory() : _open = null;

  late final Future<LazyBox<Object?>?> _box = _opened();

  Future<LazyBox<Object?>?> _opened() async {
    try {
      return await _open?.call();
    } catch (e) {
      debugPrint('Notice: thumbnail storage unavailable: ${e.runtimeType}');
      return null;
    }
  }

  /// The time is part of the key, so old entries are found without reading them.
  static String _key(ChatMessage m) => [
        m.channelId ?? 'lounge',
        m.createdAt.microsecondsSinceEpoch,
        m.media!.id,
      ].join('/');

  static int _time(String key) => int.parse(key.split('/')[1]);

  Future<Uint8List?> get(ChatMessage message) async {
    final box = await _box;
    if (box == null) return _memory[_key(message)];
    if (!box.isOpen) return null;
    try {
      return await box.get(_key(message)) as Uint8List?;
    } catch (_) {
      return null;
    }
  }

  Future<void> put(ChatMessage message, Uint8List bytes) async {
    final box = await _box;
    try {
      if (box == null) {
        _memory[_key(message)] = bytes;
      } else if (box.isOpen) {
        await box.put(_key(message), bytes);
      }
      final keys = [...(box?.keys.cast<String>() ?? _memory.keys)];
      if (keys.length <= maxEntries) return;
      keys.sort((a, b) => _time(a).compareTo(_time(b)));
      // A tenth more than needed, so this is rare.
      await _delete(box, keys.take(keys.length - maxEntries * 9 ~/ 10));
    } catch (e) {
      debugPrint('Could not keep a thumbnail: ${e.runtimeType}');
    }
  }

  Future<void> dropGroup(String channelId) async {
    final box = await _box;
    if (box != null && !box.isOpen) return;
    final keys = [...(box?.keys.cast<String>() ?? _memory.keys)];
    await _delete(box, keys.where((k) => k.startsWith('$channelId/')));
  }

  Future<void> _delete(LazyBox<Object?>? box, Iterable<String> keys) async {
    if (box == null) {
      keys.toList().forEach(_memory.remove);
    } else {
      await box.deleteAll(keys);
    }
  }
}
