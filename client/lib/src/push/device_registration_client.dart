import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:meowgram_client/src/config/app_config.dart';

class DeviceRegistrationClient {
  final http.Client _client;
  final String? endpoint;
  DeviceRegistrationClient({http.Client? client, this.endpoint})
    : _client = client ?? http.Client();

  /// Declares that this app can show group activity; without that, the server
  /// alerts it for the lounge only. Servers before 2.1 reject the extra field.
  Future<void> register(String token, String bearer) async {
    final status = await _send('PUT', token, bearer, const {
      'capabilities': {'conversations': true},
    });
    if (status == 400) {
      _check(await _send('PUT', token, bearer));
    } else {
      _check(status);
    }
  }

  Future<void> unregister(String token, String bearer) async =>
      _check(await _send('DELETE', token, bearer));

  Future<int> _send(
    String method,
    String token,
    String bearer, [
    Map<String, Object> extra = const {},
  ]) async {
    if (token.isEmpty || bearer.isEmpty) {
      throw StateError('Signed-in device required');
    }
    final request =
        http.Request(method, Uri.parse(endpoint ?? AppConfig.pushDeviceUrl))
          ..headers.addAll({
            'Authorization': 'Bearer $bearer',
            'Content-Type': 'application/json',
          })
          ..body = jsonEncode({'token': token, ...extra});
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 10));
    await response.stream.drain<void>().timeout(const Duration(seconds: 10));
    return response.statusCode;
  }

  static void _check(int status) {
    if (status != 204) {
      throw StateError('Device registration failed ($status)');
    }
  }
}
