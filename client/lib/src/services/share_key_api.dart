import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:meowgram_client/src/config/app_config.dart';

/// A setup code request that failed. [message] is safe to show.
class ShareKeyException implements Exception {
  /// HTTP status, or 0 when the server could not be reached.
  final int status;
  const ShareKeyException(this.status);

  String get message => switch (status) {
        0 => 'You seem to be offline. Try again when connected.',
        401 => 'Your session has expired. Try again in a moment.',
        _ => 'The server had a problem. Try again in a moment.',
      };

  @override
  String toString() => 'ShareKeyException($status)';
}

/// When the person's setup code was last used, and when it ends. The code itself
/// is shown only when it is made.
class ShareKeyInfo {
  final DateTime expiresAt;
  final DateTime? lastUsedAt;

  const ShareKeyInfo({required this.expiresAt, this.lastUsedAt});
}

/// Client for the server's `share_key_path`: the key that lets the iPhone
/// Shortcut post photos as this person.
class ShareKeyApi {
  static const Duration timeout = Duration(seconds: 15);

  final String path;
  final http.Client _client;
  final String? Function() _token;

  ShareKeyApi({
    required this.path,
    required String? Function() tokenProvider,
    http.Client? client,
  })  : _client = client ?? http.Client(),
        _token = tokenProvider;

  /// The signed file that adds the Shortcut, served next to the web app.
  static Uri get shortcutFile =>
      Uri.parse('${AppConfig.apiBaseUrl}/').resolve('/send-to-meowgram.shortcut');

  /// Null when there is no working code.
  Future<ShareKeyInfo?> current() async {
    final response = await _send('GET');
    if (response.statusCode == 404) return null;
    final body = _body(response, 200);
    final ends = DateTime.tryParse('${body['expires_at']}');
    if (ends == null) throw const ShareKeyException(500);
    return ShareKeyInfo(
      expiresAt: ends,
      lastUsedAt: DateTime.tryParse('${body['last_used_at']}'),
    );
  }

  /// Makes a new setup code and ends the old one. It holds the server's address
  /// too, so there is one thing to paste; client/shortcut/build.py splits it.
  Future<String> create() async {
    final key = _body(await _send('POST'), 201)['key'];
    if (key is! String) throw const ShareKeyException(500);
    return '${Uri.parse(AppConfig.apiBaseUrl).origin}#$key';
  }

  Future<void> turnOff() async {
    final response = await _send('DELETE');
    if (response.statusCode != 204) {
      throw ShareKeyException(response.statusCode);
    }
  }

  Map<dynamic, dynamic> _body(http.Response response, int expected) {
    if (response.statusCode != expected) {
      throw ShareKeyException(response.statusCode);
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    return body is Map ? body : const {};
  }

  Future<http.Response> _send(String method) async {
    final request = http.Request(
      method,
      Uri.parse('${AppConfig.apiBaseUrl}/').resolve(path),
    )..headers['Authorization'] = 'Bearer ${_token() ?? ''}';
    try {
      return await http.Response.fromStream(
        await _client.send(request).timeout(timeout),
      ).timeout(timeout);
    } on Exception {
      throw const ShareKeyException(0);
    }
  }
}
