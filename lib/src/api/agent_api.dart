import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../agent_store.dart';
import '../config.dart';

class AgentApiException implements Exception {
  AgentApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  /// 401 = the backend no longer knows this device (wiped / deleted in the panel).
  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() =>
      statusCode == 0 ? message : '$message (HTTP $statusCode)';
}

/// HTTP client for the backend's /agent/* endpoints.
///
/// Responses use the app envelope `{ status, message: { en, bn }, data }`.
class AgentApi {
  AgentApi(String serverUrl, {this.credentials, http.Client? client})
    : baseUrl = serverUrl.trim().replaceAll(RegExp(r'/+$'), ''),
      _client = client ?? http.Client();

  final String baseUrl;
  final AgentCredentials? credentials;
  final http.Client _client;

  factory AgentApi.forDevice(AgentCredentials c) =>
      AgentApi(c.serverUrl, credentials: c);

  Map<String, String> get _headers => {
    'content-type': 'application/json',
    'accept': 'application/json',
    // ngrok's free tunnel shows a browser warning page unless this header is set
    'ngrok-skip-browser-warning': '1',
    if (credentials != null) 'x-device-id': credentials!.deviceUid,
    if (credentials != null) 'x-device-secret': credentials!.deviceSecret,
  };

  Future<Map<String, Object?>> enroll({
    required String enrollmentCode,
    required String managementMode,
    required Map<String, Object?> device,
  }) async => _data(
    await _post('/agent/enroll', {
      'enrollmentCode': enrollmentCode,
      'managementMode': managementMode,
      'device': device,
    }),
  );

  Future<Map<String, Object?>> checkin(Map<String, Object?> body) async =>
      _data(await _post('/agent/checkin', body));

  Future<Map<String, Object?>> policy() async =>
      _data(await _send('GET', '/agent/policy'));

  Future<void> commandResult(
    String uid, {
    required bool success,
    String? error,
  }) async {
    await _post('/agent/commands/$uid/result', {
      'status': success ? 'SUCCEEDED' : 'FAILED',
      if (error != null)
        'error': error.length > 900 ? error.substring(0, 900) : error,
    });
  }

  Future<Map<String, Object?>> securityEvent(
    String type,
    Map<String, Object?> details,
  ) async => _data(
    await _post('/agent/security-events', {'type': type, 'details': details}),
  );

  /// Existing field-app endpoint — same device credentials.
  Future<void> submitLocations(List<Map<String, Object?>> points) async {
    await _post('/mobile/device/locations', {'points': points});
  }

  // ─── internals ───

  Future<http.Response> _post(String path, Map<String, Object?> body) =>
      _send('POST', path, body);

  Future<http.Response> _send(
    String method,
    String path, [
    Map<String, Object?>? body,
  ]) async {
    final uri = Uri.parse('$baseUrl$path');
    http.Response response;
    try {
      response = method == 'GET'
          ? await _client
                .get(uri, headers: _headers)
                .timeout(AgentConfig.httpTimeout)
          : await _client
                .post(uri, headers: _headers, body: jsonEncode(body ?? {}))
                .timeout(AgentConfig.httpTimeout);
    } on SocketException catch (e) {
      throw AgentApiException(0, 'Cannot reach $baseUrl (${e.message})');
    } on HttpException catch (e) {
      throw AgentApiException(0, 'Network error: ${e.message}');
    } on Exception catch (e) {
      throw AgentApiException(0, 'Network error: $e');
    }
    if (response.statusCode >= 400) {
      throw AgentApiException(response.statusCode, _message(response.body));
    }
    return response;
  }

  Map<String, Object?> _data(http.Response response) {
    final decoded = jsonDecode(response.body);
    if (decoded is Map && decoded['data'] is Map) {
      return Map<String, Object?>.from(decoded['data'] as Map);
    }
    return {};
  }

  String _message(String body) {
    try {
      final decoded = jsonDecode(body);
      final message = decoded is Map ? decoded['message'] : null;
      if (message is Map) return '${message['en'] ?? message}';
      if (message is String) return message;
      if (message is List) return message.join(', ');
    } catch (_) {}
    return body.isEmpty ? 'Request failed' : body;
  }
}
