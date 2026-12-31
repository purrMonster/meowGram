import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:meowgram_client/src/media/media_platform.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/media_tile.dart';
import 'package:video_player/video_player.dart';

/// One photo or video, as large as the screen allows.
class MediaViewerScreen extends StatelessWidget {
  final ChatMessage message;
  final MediaService media;
  final String sender;

  const MediaViewerScreen({
    super.key,
    required this.message,
    required this.media,
    required this.sender,
  });

  Future<void> _save(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(content: Text('Downloading the original…')),
    );
    try {
      final bytes = await media.download(message.media!, MediaForm.original);
      final time =
          DateFormat('yyyy-MM-dd HH.mm').format(message.createdAt.toLocal());
      saveFile(bytes, 'meowGram $time.${fileExtension(bytes)}');
    } on MediaException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final shared = message.media!;
    final time = DateFormat.yMMMd().add_jm().format(message.createdAt.toLocal());
    return Theme(
      data: AppTheme.dark,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(sender),
              Text(time, style: AppTheme.dark.textTheme.bodySmall),
            ],
          ),
          actions: [
            if (canSaveFile)
              Builder(
                builder: (context) => IconButton(
                  icon: const Icon(Icons.download_rounded),
                  tooltip: 'Download the original',
                  onPressed: () => _save(context),
                ),
              ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: shared.isVideo
                    ? VideoView(media: media, shared: shared)
                    : InteractiveViewer(
                        maxScale: 6,
                        child: SizedBox.expand(
                          child: ProgressivePicture(
                            message: message,
                            media: media,
                            fit: BoxFit.contain,
                            upToOriginal: true,
                          ),
                        ),
                      ),
              ),
              if (shared.caption.isNotEmpty)
                Container(
                  constraints: const BoxConstraints(maxHeight: 140),
                  padding: const EdgeInsets.all(16),
                  child: SingleChildScrollView(
                    child: SelectableText(shared.caption),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The file's usual extension, from its first bytes.
String fileExtension(List<int> bytes) {
  String text(int from, int to) =>
      bytes.length < to ? '' : String.fromCharCodes(bytes.sublist(from, to));
  if (text(4, 8) == 'ftyp') {
    final brand = text(8, 12);
    if (brand == 'qt  ') return 'mov';
    if (brand.startsWith('3g')) return '3gp';
    return RegExp('^(hei|hev|mif1|msf1)').hasMatch(brand) ? 'heic' : 'mp4';
  }
  if (text(1, 4) == 'PNG') return 'png';
  if (text(0, 3) == 'GIF') return 'gif';
  if (text(8, 12) == 'WEBP') return 'webp';
  return 'jpg';
}

/// Plays one video: streamed where the platform can sign in to the server by
/// itself, otherwise downloaded first.
class VideoView extends StatefulWidget {
  final MediaService media;
  final MessageMedia shared;

  const VideoView({super.key, required this.media, required this.shared});

  @override
  State<VideoView> createState() => _VideoViewState();
}

class _VideoViewState extends State<VideoView> {
  VideoPlayerController? _player;
  void Function()? _release;
  double _progress = 0;
  String? _problem;
  bool _opened = false;
  bool get _playsHere => canStreamVideo || canPlayDownloaded;

  @override
  void initState() {
    super.initState();
    if (_playsHere) unawaited(_start());
  }

  Future<void> _start() async {
    setState(() {
      _problem = null;
      _progress = 0;
      _opened = true;
    });
    final media = widget.media;
    try {
      if (canStreamVideo) {
        _player = streamedVideo(
          media.mediaUri(widget.shared, MediaForm.video),
          media.headers,
        );
      } else {
        final bytes = await media.download(
          widget.shared,
          MediaForm.video,
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
        );
        if (!mounted) return;
        if (!canPlayDownloaded) {
          final name = 'video.${fileExtension(bytes)}';
          final opened = await openInOtherApp(bytes, name);
          if (!mounted) return;
          setState(() {
            _opened = false;
            if (!opened) _problem = 'No app on this computer plays this video.';
          });
          return;
        }
        final (player, release) = downloadedVideo(bytes);
        _player = player;
        _release = release;
      }
      final player = _player!;
      await player.initialize();
      if (!mounted || _player != player) return;
      player.addListener(_onPlayer);
      setState(() {});
      // Browsers may refuse to start with sound; the button still works.
      await player.play().catchError((Object _) {});
    } on MediaException catch (e) {
      _fail(e.message);
    } catch (_) {
      _fail(
        canSaveFile
            ? 'This browser can’t play the video. You can download it instead.'
            : 'This video can’t be played right now.',
      );
    }
  }

  void _onPlayer() {
    if (!mounted) return;
    if (_player?.value.hasError ?? false) {
      _fail('The video stopped. Check your connection.');
    } else {
      setState(() {});
    }
  }

  void _fail(String problem) {
    if (!mounted) return;
    _close();
    setState(() => _problem = problem);
  }

  void _close() {
    final player = _player;
    final release = _release;
    _player = null;
    _release = null;
    player?.removeListener(_onPlayer);
    unawaited(
      (player?.dispose() ?? Future.value())
          .catchError((Object _) {})
          .whenComplete(() => release?.call()),
    );
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    if (_problem != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline_rounded, size: 40),
            const SizedBox(height: 12),
            Text(_problem!, textAlign: TextAlign.center),
            TextButton(onPressed: _start, child: const Text('Try again')),
          ],
        ),
      );
    }
    if (!_opened) {
      return Center(
        child: FilledButton.icon(
          onPressed: _start,
          icon: const Icon(Icons.play_arrow_rounded),
          label: const Text('Open in video player'),
        ),
      );
    }
    if (player == null || !player.value.isInitialized) {
      return Center(
        child: CircularProgressIndicator(
          value: _progress > 0 && _progress < 1 ? _progress : null,
        ),
      );
    }
    final playing = player.value.isPlaying;
    final ended = player.value.isCompleted;
    return Column(
      children: [
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: player.value.aspectRatio,
              child: VideoPlayer(player),
            ),
          ),
        ),
        Row(
          children: [
            IconButton(
              iconSize: 32,
              icon: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              ),
              tooltip: playing ? 'Pause' : 'Play',
              onPressed: () async {
                if (playing) return player.pause();
                if (ended) await player.seekTo(Duration.zero);
                await player.play();
              },
            ),
            Expanded(
              child: VideoProgressIndicator(player, allowScrubbing: true),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                '${_clock(player.value.position)} / ${_clock(player.value.duration)}',
                style: const TextStyle(fontSize: 13, fontFeatures: AppTheme.tabular),
              ),
            ),
          ],
        ),
      ],
    );
  }

  static String _clock(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}
