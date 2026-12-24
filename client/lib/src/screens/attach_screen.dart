import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:meowgram_client/src/media/media_platform.dart';
import 'package:meowgram_client/src/media/media_service.dart';

/// Replaced by tests.
ImagePicker mediaPicker = ImagePicker();

/// Most files that can be chosen at once.
const int maxPicked = 10;

enum _Source { photo, video, library }

/// Asks for photos and videos: from the library, or the camera where there is
/// one. Empty if the person changed their mind.
Future<List<XFile>> pickMedia(BuildContext context) async {
  var source = _Source.library;
  // A phone's browser offers the camera in its own file choice.
  if (!kIsWeb && mediaPicker.supportsImageSource(ImageSource.camera)) {
    final chosen = await showModalBottomSheet<_Source>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (value, icon, label) in const [
              (_Source.library, Icons.photo_library_outlined, 'Choose from library'),
              (_Source.photo, Icons.photo_camera_outlined, 'Take a photo'),
              (_Source.video, Icons.videocam_outlined, 'Record a video'),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                onTap: () => Navigator.of(context).pop(value),
              ),
          ],
        ),
      ),
    );
    if (chosen == null) return const [];
    source = chosen;
  }
  try {
    switch (source) {
      case _Source.library:
        // Some platforms ignore the limit.
        final files = await mediaPicker.pickMultipleMedia(limit: maxPicked);
        return files.take(maxPicked).toList();
      case _Source.photo:
        final file = await mediaPicker.pickImage(source: ImageSource.camera);
        return [if (file != null) file];
      case _Source.video:
        final file = await mediaPicker.pickVideo(source: ImageSource.camera);
        return [if (file != null) file];
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Couldn’t open that. Check the app’s permissions.'),
        ),
      );
    }
    return const [];
  }
}

/// A last look before sharing. Pops the caption, or null to share nothing.
class AttachScreen extends StatefulWidget {
  final List<XFile> files;

  /// Who will see it, as in "Share with the lounge".
  final String place;

  const AttachScreen({super.key, required this.files, required this.place});

  @override
  State<AttachScreen> createState() => _AttachScreenState();
}

class _AttachScreenState extends State<AttachScreen> {
  final TextEditingController _caption = TextEditingController();
  late final List<Future<bool>> _isVideo = [
    for (final f in widget.files)
      MediaService.looksLikeVideo(f).catchError((Object _) => false),
  ];

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  void _share() => Navigator.of(context).pop(_caption.text);

  @override
  Widget build(BuildContext context) {
    final count = widget.files.length;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Share with ${widget.place}',
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: count == 1
                  ? Padding(
                      padding: const EdgeInsets.all(16),
                      child: Center(child: _preview(0)),
                    )
                  : GridView.extent(
                      maxCrossAxisExtent: 220,
                      padding: const EdgeInsets.all(16),
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      children: [for (var i = 0; i < count; i++) _preview(i)],
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _caption,
                      maxLength: 1000,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: 'Caption (optional)',
                        helperText:
                            count == 1 ? null : 'Goes with the first one.',
                        border: const OutlineInputBorder(),
                        counterText: '',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: FilledButton.icon(
                      onPressed: _share,
                      icon: const Icon(Icons.send_rounded, size: 18),
                      label: Text(count == 1 ? 'Share' : 'Share $count'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _preview(int i) => FutureBuilder<bool>(
        future: _isVideo[i],
        builder: (context, isVideo) => switch (isVideo.data) {
          null => const SizedBox.shrink(),
          true => _icon(Icons.movie_outlined, 'Video'),
          false => ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: pickedPicture(
                widget.files[i],
                (context, error, stack) =>
                    _icon(Icons.image_outlined, 'No preview'),
              ),
            ),
        },
      );

  Widget _icon(IconData icon, String label) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 160, minHeight: 160),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 48, color: colors.primary),
          const SizedBox(height: 8),
          Text(label),
        ],
      ),
    );
  }
}
