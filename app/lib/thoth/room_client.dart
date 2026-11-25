/// Client for the Room1 (thothNode) local HTTP API.
///
/// The node serves a JSON API on the LAN (default port 5000) behind a local
/// bearer token. `POST /api/auth/login` exchanges Brain account credentials
/// for that token; the node verifies ownership against Brain before issuing
/// it, so the app never stores the raw node token in the UI.
///
/// Routes mirrored here live in `thoth/thoth/local_api/server.py` — keep the
/// two in sync when endpoints change.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class RoomApiException implements Exception {
  RoomApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'RoomApiException($statusCode): $message';
}

class RoomClient {
  RoomClient({required this.baseUrl, this.token, http.Client? httpClient}) : _http = httpClient ?? http.Client();

  /// e.g. `http://10.0.0.24:5000` — no trailing slash.
  final String baseUrl;
  final String? token;
  final http.Client _http;

  static const Duration _timeout = Duration(seconds: 15);

  Uri _uri(String path, [Map<String, String>? query]) => Uri.parse('$baseUrl$path').replace(queryParameters: query);

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (token != null && token!.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    final uri = _uri(path, query);
    late http.Response resp;
    try {
      switch (method) {
        case 'GET':
          resp = await _http.get(uri, headers: _headers).timeout(_timeout);
        case 'POST':
          resp = await _http.post(uri, headers: _headers, body: jsonEncode(body ?? {})).timeout(_timeout);
        case 'PUT':
          resp = await _http.put(uri, headers: _headers, body: jsonEncode(body ?? {})).timeout(_timeout);
        default:
          throw ArgumentError('unsupported method $method');
      }
    } on TimeoutException {
      throw RoomApiException(0, 'timed out reaching $baseUrl');
    } on http.ClientException catch (e) {
      throw RoomApiException(0, e.message);
    }
    Map<String, dynamic> decoded;
    try {
      decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    } catch (_) {
      decoded = {'error': resp.body};
    }
    if (resp.statusCode >= 400) {
      throw RoomApiException(resp.statusCode, '${decoded['error'] ?? resp.statusCode}');
    }
    return decoded;
  }

  /// Portal sign-in: Brain username/password → node local token (ownership-gated).
  Future<String> login(String username, String password) async {
    final resp = await _request('POST', '/api/auth/login', body: {'username': username, 'password': password});
    final tok = resp['token'];
    if (tok is! String || tok.isEmpty) {
      throw RoomApiException(502, 'login did not return a token');
    }
    return tok;
  }

  // --- status -------------------------------------------------------------

  Future<Map<String, dynamic>> health() => _request('GET', '/api/v1/health');
  Future<Map<String, dynamic>> capabilities() => _request('GET', '/api/v1/capabilities');
  Future<Map<String, dynamic>> aiStatus() => _request('GET', '/api/v1/ai/status');
  Future<Map<String, dynamic>> room() => _request('GET', '/api/v1/room');
  Future<Map<String, dynamic>> esp32() => _request('GET', '/api/v1/esp32');

  /// Replace the `room/v1` layout document (dims, named zones, ...).
  Future<Map<String, dynamic>> putRoom(Map<String, dynamic> doc) => _request('PUT', '/api/v1/room', body: doc);

  /// Earbuds voice-cue state: idle|listening|processing|speaking.
  Future<Map<String, dynamic>> wearableSession(String deviceId, String state) =>
      _request('POST', '/api/v1/wearables/session', body: {'device_id': deviceId, 'state': state});

  /// `{known, seen_now, links}` — wearables Room1 sees/links over BLE.
  Future<Map<String, dynamic>> bleDevices() => _request('GET', '/api/v1/ble/devices');

  Future<List<dynamic>> predictions({int limit = 50}) async {
    final resp = await _request('GET', '/api/v1/predictions', query: {'limit': '$limit'});
    return (resp['predictions'] as List?) ?? const [];
  }

  // --- task models (two-models-per-task switching + calibration) ----------

  /// {task: {active, models:[{id,...}]}, ..., latest: {...}}
  Future<Map<String, dynamic>> taskModels() => _request('GET', '/api/v1/task-models');

  Future<Map<String, dynamic>> setActiveModel(String task, String model) =>
      _request('PUT', '/api/v1/task-models/active', body: {'task': task, 'model': model});

  Future<Map<String, dynamic>> calibrationStatus() => _request('GET', '/api/v1/task-models/calibration');

  Future<Map<String, dynamic>> calibrationStart(String kind, {List<String>? steps}) =>
      _request('POST', '/api/v1/task-models/calibration/start',
          body: {'kind': kind, if (steps != null) 'steps': steps});

  Future<Map<String, dynamic>> calibrationStep(String label, String action) =>
      _request('POST', '/api/v1/task-models/calibration/step', body: {'label': label, 'action': action});

  Future<Map<String, dynamic>> calibrationFinish() => _request('POST', '/api/v1/task-models/calibration/finish');

  // --- AI -----------------------------------------------------------------

  Future<Map<String, dynamic>> chat(List<Map<String, String>> messages, {int maxTokens = 512}) =>
      _request('POST', '/api/v1/ai/chat', body: {'messages': messages, 'max_tokens': maxTokens});

  Future<Map<String, dynamic>> tts(String text) => _request('POST', '/api/v1/ai/tts', body: {'text': text});

  Future<Map<String, dynamic>> stt(String wavB64, {String? language}) =>
      _request('POST', '/api/v1/ai/stt', body: {'audio_b64': wavB64, if (language != null) 'language': language});

  // --- tasks (drive-synced folders, Codex/local execution) ----------------

  Future<List<dynamic>> listTasks() async {
    final resp = await _request('GET', '/api/v1/tasks');
    return (resp['tasks'] as List?) ?? const [];
  }

  Future<Map<String, dynamic>> getTask(String id) => _request('GET', '/api/v1/tasks/$id');

  Future<Map<String, dynamic>> createTask(String title, String goal, {String route = 'auto'}) =>
      _request('POST', '/api/v1/tasks', body: {'title': title, 'goal': goal, 'route': route});

  Future<Map<String, dynamic>> runTask(String id) => _request('POST', '/api/v1/tasks/$id/run');

  Future<Map<String, dynamic>> cancelTask(String id) => _request('POST', '/api/v1/tasks/$id/cancel');

  Future<List<dynamic>> taskFiles(String id, {String sub = 'outputs'}) async {
    final resp = await _request('GET', '/api/v1/tasks/$id/files', query: {'sub': sub});
    return (resp['files'] as List?) ?? const [];
  }

  void dispose() => _http.close();
}
