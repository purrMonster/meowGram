import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:meowgram_client/src/config/app_config.dart';

/// Registers this browser's push subscription with the server's `web_push.path`.
class WebPushApi {
  static const Duration timeout = Duration(seconds: 15);

  final String path;
  final http.Client _client;
  final String? Function() _token;

  WebPushApi({
    required this.path,
    required String? Function() tokenProvider,
    http.Client? client,
  })  : _client = client ?? http.Client(),
        _token = tokenProvider;

  /// Sends the subscription as the browser gave it. Throws on anything but 204.
  Future<void> register(Map<String, Object?> subscription) =>
      _send('PUT', subscription);

  Future<void> unregister(String endpoint) =>
      _send('DELETE', {'endpoint': endpoint});

  Future<void> _send(String method, Map<String, Object?> body) async {
    final token = _token();
    if (token == null || token.isEmpty) throw StateError('Not signed in');
    final request = http.Request(
      method,
      Uri.parse('${AppConfig.apiBaseUrl}/').resolve(path),
    )
      ..headers.addAll({
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      })
      ..body = jsonEncode(body);
    final response = await http.Response.fromStream(
      await _client.send(request).timeout(timeout),
    ).timeout(timeout);
    if (response.statusCode != 204) {
      throw WebPushException(response.statusCode);
    }
  }
}

class WebPushException implements Exception {
  final int status;
  const WebPushException(this.status);

  /// Safe to show: never includes the subscription.
  String get message => switch (status) {
        400 => 'This browser’s notification service isn’t supported.',
        401 => 'Your session has expired. Try again in a moment.',
        404 => 'This server doesn’t send notifications to browsers.',
        _ => 'The server had a problem. Try again in a moment.',
      };

  @override
  String toString() => 'WebPushException($status)';
}
