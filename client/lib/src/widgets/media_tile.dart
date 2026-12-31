import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/screens/media_viewer_screen.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';

/// The picture of a photo or video message. Opens it in full when tapped.
class MediaTile extends StatelessWidget {
  final ChatMessage message;
  final MediaService media;
  final String sender;

  const MediaTile({
    super.key,
    required this.message,
    required this.media,
    required this.sender,
  });

  @override
  Widget build(BuildContext context) {
    // Follows the bubble it sits in, 4 points further in.
    final corners = BorderRadius.circular(Corners.bubble - 4);
    final isVideo = message.media!.isVideo;
    return LayoutBuilder(
      builder: (context, constraints) {
        final side = min(260.0, constraints.maxWidth);
        return Semantics(
          button: true,
          image: true,
          label: '${isVideo ? 'Video' : 'Photo'} from $sender',
          child: InkWell(
            borderRadius: corners,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                fullscreenDialog: true,
                builder: (_) => MediaViewerScreen(
                  message: message,
                  media: media,
                  sender: sender,
                ),
              ),
            ),
            child: ClipRRect(
              borderRadius: corners,
              // Always the same size, so nothing jumps when pictures arrive.
              child: SizedBox.square(
                dimension: side,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ProgressivePicture(
                      key: ValueKey(message.media!.id),
                      message: message,
                      media: media,
                      fit: BoxFit.cover,
                      coverSide: (side * MediaQuery.devicePixelRatioOf(context))
                          .ceil(),
                    ),
                    if (isVideo)
                      const Center(
                        child: CircleAvatar(
                          radius: 26,
                          backgroundColor: Colors.black54,
                          foregroundColor: Colors.white,
                          child: Icon(Icons.play_arrow_rounded, size: 34),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Shows the thumbnail as soon as possible, then the sharper preview, and with
/// [upToOriginal] the photo as it was sent.
class ProgressivePicture extends StatefulWidget {
  final ChatMessage message;
  final MediaService media;
  final BoxFit fit;

  /// The side, in physical pixels, of the square this fills. The picture is kept
  /// in memory no larger than that takes. Null keeps all of it.
  final int? coverSide;

  /// The original can be many times the preview's size to download.
  final bool upToOriginal;

  const ProgressivePicture({
    super.key,
    required this.message,
    required this.media,
    required this.fit,
    this.coverSide,
    this.upToOriginal = false,
  });

  @override
  State<ProgressivePicture> createState() => _ProgressivePictureState();
}

class _ProgressivePictureState extends State<ProgressivePicture> {
  /// Longest side of an original on screen. Some phones can't draw larger ones,
  /// and a 48-megapixel photo would take 190 MB of memory.
  static const int _maxSide = 4096;

  ImageProvider? _picture;
  ImageProvider? _original;
  MediaException? _error;

  @override
  void initState() {
    super.initState();
    final shared = widget.message.media!;
    final preview = widget.media.peek(shared, MediaForm.preview);
    final bytes = preview ?? widget.media.peek(shared, MediaForm.thumbnail);
    if (bytes != null) _picture = _provider(bytes);
    if (preview == null) {
      _load();
    } else if (widget.upToOriginal) {
      _loadOriginal();
    }
  }

  @override
  void dispose() {
    // Too large to keep around for a photo that may not be opened again.
    _original?.evict();
    super.dispose();
  }

  ImageProvider _provider(Uint8List bytes) {
    final side = widget.coverSide;
    return side == null ? MemoryImage(bytes) : _CoverImage(bytes, side);
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    for (final form in [MediaForm.thumbnail, MediaForm.preview]) {
      try {
        final bytes = await widget.media.picture(widget.message, form);
        if (!mounted) return;
        setState(() => _picture = _provider(bytes));
      } on MediaException catch (e) {
        if (!mounted) return;
        // A thumbnail is good enough, for example offline.
        if (_picture == null) setState(() => _error = e);
        return;
      }
    }
    if (widget.upToOriginal) await _loadOriginal();
  }

  /// Replaces the preview only once the original is ready to be drawn. If it
  /// can't be loaded or read (HEIC, in most browsers), the preview stays.
  Future<void> _loadOriginal() async {
    final Uint8List bytes;
    try {
      bytes = await widget.media
          .download(widget.message.media!, MediaForm.original);
    } on MediaException {
      return;
    }
    if (!mounted) return;
    final original = _original = ResizeImage(
      MemoryImage(bytes),
      width: _maxSide,
      height: _maxSide,
      policy: ResizeImagePolicy.fit,
    );
    var readable = true;
    await precacheImage(
      original,
      context,
      onError: (_, __) => readable = false,
    );
    if (!mounted) {
      // Decoding finished after dispose, and put it back in the cache.
      unawaited(original.evict());
      return;
    }
    if (readable) setState(() => _picture = original);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final picture = _picture;
    if (picture != null) {
      return Image(
        image: picture,
        fit: widget.fit,
        gaplessPlayback: true,
        excludeFromSemantics: true,
        errorBuilder: (context, error, stack) => _notice(
          colors,
          Icons.broken_image_outlined,
          'Can’t show this picture.',
        ),
      );
    }
    final error = _error;
    if (error == null) {
      return ColoredBox(
        color: colors.surfaceContainerHigh,
        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    return _notice(
      colors,
      Icons.image_not_supported_outlined,
      error.message,
      retry: error.isTemporary || error.status == 401,
    );
  }

  Widget _notice(
    ColorScheme colors,
    IconData icon,
    String text, {
    bool retry = false,
  }) =>
      ColoredBox(
        color: colors.surfaceContainerHigh,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: colors.onSurfaceVariant),
                const SizedBox(height: 8),
                Text(
                  text,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
                ),
                if (retry)
                  TextButton(onPressed: _load, child: const Text('Try again')),
              ],
            ),
          ),
        ),
      );
}

/// A picture just large enough to cover a square of [side] pixels. Limiting only
/// its width, as [Image.memory] can, leaves wide pictures too low for the square,
/// and stretching them back up blurs them.
@immutable
class _CoverImage extends ImageProvider<_CoverImage> {
  final Uint8List bytes;
  final int side;

  const _CoverImage(this.bytes, this.side);

  @override
  Future<_CoverImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _CoverImage key,
    ImageDecoderCallback decode,
  ) {
    final whole = MemoryImage(bytes);
    return whole.loadImage(
      whole,
      (buffer, {getTargetSize}) => decode(
        buffer,
        getTargetSize: (width, height) {
          // One side is enough: the other follows. Never larger than it is.
          return width < height
              ? ui.TargetImageSize(width: min(side, width))
              : ui.TargetImageSize(height: min(side, height));
        },
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _CoverImage && other.bytes == bytes && other.side == side;

  @override
  int get hashCode => Object.hash(bytes, side);
}
