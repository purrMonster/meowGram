import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:meowgram_client/src/config/app_config.dart';

/// An alert request that failed. [message] is safe to show.
class AlertsException implements Exception {
  /// HTTP status, or 0 when the server could not be reached.
  final int status;
  const AlertsException(this.status);

  String get message => switch (status) {
        0 => 'You seem to be offline. Try again when connected.',
        401 => 'Your session has expired. Try again in a moment.',
        404 => 'This server doesn’t send alerts.',
        429 => 'That’s enough tests for now. Wait a minute.',
        502 => 'The alert service didn’t take the test. Try again in a moment.',
        _ => 'The server had a problem. Try again in a moment.',
      };

  @override
  String toString() => 'AlertsException($status)';
}

/// Where the ntfy app finds one person's alerts. Whoever knows [topic] can
/// receive them, so it is only ever shown to that person.
class AlertAddress {
  static const String publicServer = 'https://ntfy.sh';

  final String server;
  final String topic;

  const AlertAddress({required this.server, required this.topic});

  /// The ntfy app uses this server unless told otherwise.
  bool get isPublicServer => server == publicServer;
}

/// Client for the server's `alerts_path`.
class AlertsApi {
  static const Duration timeout = Duration(seconds: 15);

  final String path;
  final http.Client _client;
  final String? Function() _token;

  AlertsApi({
    required this.path,
    required String? Function() tokenProvider,
    http.Client? client,
  })  : _client = client ?? http.Client(),
        _token = tokenProvider;

  Future<AlertAddress> address() async {
    final response = await _send('GET', path, 200);
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    if (body case {'server': final String server, 'topic': final String topic}) {
      return AlertAddress(server: server, topic: topic);
    }
    throw const AlertsException(500);
  }

  /// Sends one alert to the signed-in person.
  Future<void> sendTest() => _send('POST', '$path/test', 204);

  Future<http.Response> _send(String method, String path, int expected) async {
    final request = http.Request(
      method,
      Uri.parse('${AppConfig.apiBaseUrl}/').resolve(path),
    )..headers['Authorization'] = 'Bearer ${_token() ?? ''}';
    final http.Response response;
    try {
      response = await http.Response.fromStream(
        await _client.send(request).timeout(timeout),
      ).timeout(timeout);
    } on Exception {
      throw const AlertsException(0);
    }
    if (response.statusCode != expected) {
      throw AlertsException(response.statusCode);
    }
    return response;
  }
}
