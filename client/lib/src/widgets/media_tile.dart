import 'dart:math';
import 'dart:typed_data';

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
                      cacheWidth: (side * MediaQuery.devicePixelRatioOf(context))
                          .round(),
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

/// Shows the thumbnail as soon as possible, then the sharper preview.
class ProgressivePicture extends StatefulWidget {
  final ChatMessage message;
  final MediaService media;
  final BoxFit fit;
  final int? cacheWidth;

  const ProgressivePicture({
    super.key,
    required this.message,
    required this.media,
    required this.fit,
    this.cacheWidth,
  });

  @override
  State<ProgressivePicture> createState() => _ProgressivePictureState();
}

class _ProgressivePictureState extends State<ProgressivePicture> {
  Uint8List? _bytes;
  MediaException? _error;

  @override
  void initState() {
    super.initState();
    final shared = widget.message.media!;
    _bytes = widget.media.peek(shared, MediaForm.preview) ??
        widget.media.peek(shared, MediaForm.thumbnail);
    if (widget.media.peek(shared, MediaForm.preview) == null) _load();
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    for (final form in [MediaForm.thumbnail, MediaForm.preview]) {
      try {
        final bytes = await widget.media.picture(widget.message, form);
        if (!mounted) return;
        setState(() => _bytes = bytes);
      } on MediaException catch (e) {
        if (!mounted) return;
        // A thumbnail is good enough, for example offline.
        if (_bytes == null) setState(() => _error = e);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bytes = _bytes;
    if (bytes != null) {
      return Image.memory(
        bytes,
        fit: widget.fit,
        cacheWidth: widget.cacheWidth,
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
