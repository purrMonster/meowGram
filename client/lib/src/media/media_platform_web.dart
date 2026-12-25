import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

/// A browser can't send the sign-in header with a video it streams itself, and
/// a token must never be part of an address.
bool get canStreamVideo => false;
bool get canPlayDownloaded => true;
bool get canSaveFile => true;

VideoPlayerController streamedVideo(Uri uri, Map<String, String> headers) =>
    throw UnsupportedError('Browsers play downloaded videos');

/// The second value releases the memory; call it after the player is gone.
(VideoPlayerController, void Function()) downloadedVideo(Uint8List bytes) {
  final url = _objectUrl(bytes, 'video/mp4');
  return (
    VideoPlayerController.networkUrl(Uri.parse(url)),
    () => web.URL.revokeObjectURL(url),
  );
}

void saveFile(Uint8List bytes, String name) {
  final url = _objectUrl(bytes, 'application/octet-stream');
  (web.document.createElement('a') as web.HTMLAnchorElement)
    ..href = url
    ..download = name
    ..click();
  // Not at once: the browser may not have started reading it.
  Future<void>.delayed(
    const Duration(minutes: 1),
    () => web.URL.revokeObjectURL(url),
  );
}

Future<bool> openInOtherApp(Uint8List bytes, String name) async => false;

Widget pickedPicture(XFile file, ImageErrorWidgetBuilder errorBuilder) =>
    Image.network(
      file.path, // An object URL of the chosen file.
      fit: BoxFit.contain,
      errorBuilder: errorBuilder,
    );

String _objectUrl(Uint8List bytes, String type) => web.URL.createObjectURL(
      web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: type)),
    );
