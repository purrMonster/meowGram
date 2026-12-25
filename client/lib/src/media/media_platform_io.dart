import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

/// Whether [streamedVideo] works; otherwise the file has to be downloaded first.
bool get canStreamVideo =>
    Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

/// Whether downloaded bytes can be played inside the app.
bool get canPlayDownloaded => false;

/// Whether [saveFile] works.
bool get canSaveFile => false;

VideoPlayerController streamedVideo(Uri uri, Map<String, String> headers) =>
    VideoPlayerController.networkUrl(uri, httpHeaders: headers);

(VideoPlayerController, void Function()) downloadedVideo(Uint8List bytes) =>
    throw UnsupportedError('Videos are streamed or opened elsewhere');

void saveFile(Uint8List bytes, String name) =>
    throw UnsupportedError('Only for browsers');

const String _folder = 'meowgram_video_';

/// Hands the video to the computer's own player.
Future<bool> openInOtherApp(Uint8List bytes, String name) async {
  // Nobody tells us when the player is done, so tidy up on the next one.
  await for (final old in Directory.systemTemp.list()) {
    if (old is Directory && old.uri.pathSegments.reversed.skip(1).first.startsWith(_folder)) {
      await old.delete(recursive: true).catchError((Object _) => old);
    }
  }
  final folder = await Directory.systemTemp.createTemp(_folder);
  final file = File('${folder.path}${Platform.pathSeparator}$name');
  await file.writeAsBytes(bytes, flush: true);
  return launchUrl(Uri.file(file.path));
}

/// A picture that was chosen but not sent yet.
Widget pickedPicture(XFile file, ImageErrorWidgetBuilder errorBuilder) =>
    Image.file(
      File(file.path),
      fit: BoxFit.contain,
      cacheWidth: 1200,
      errorBuilder: errorBuilder,
    );
