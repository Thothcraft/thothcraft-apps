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

/// How to reach the node through Brain when the LAN endpoint is unreachable
/// (phone and node on different networks). Brain forwards `{method, path,
/// body}` over the node's persistent `/v1/node/ws` tunnel and returns the
/// node's response verbatim; the node injects its own token, so only the
/// user's Brain JWT is needed here.
class RoomRelay {
  const RoomRelay({
    required this.brainBase,
    required this.deviceId,
    required this.authHeader,
    this.viaNode,
  });

  /// e.g. `https://api.thothcraft.com` — no trailing slash.
  final String brainBase;

  /// Device UUID from Brain `/v1/devices` (`id` field).
  final String deviceId;

  /// Mints a fresh `Authorization: Bearer ...` header per request (Brain
  /// JWTs expire ~hourly; a stored token would silently die mid-session).
  final Future<String> Function() authHeader;

  /// Off-LAN hop: when set, [brainBase] is the cloud and every request is
  /// wrapped one envelope deeper — POST `{cloud}/v1/nodes/{viaNode}/api`
  /// `{method: POST, path: /v1/nodes/{deviceId}/api, body: {method, path,
  /// body}}` — so it rides cloud → edge uplink → edge's own Room1 relay.
  /// Null on-LAN: brainBase is the edge itself and one envelope suffices.
  final String? viaNode;
}

/// Where node traffic's Brain leg goes: the edge's own URL while it answers,
/// else the cloud base — its `/v1/nodes/{edge-brain}/api` relays any request
/// over the edge's uplink tunnel into the local Brain (docs/design.md
/// off-LAN path). Returns '' when neither is configured.
Future<String> resolveBrainBase({required String edgeBase, required String cloudAuthBase}) async {
  final edge = edgeBase.replaceFirst(RegExp(r'/$'), '');
  if (edge.isNotEmpty) {
    try {
      final res = await http.get(Uri.parse('$edge/v1/health')).timeout(const Duration(seconds: 3));
      if (res.statusCode == 200) return edge;
    } catch (_) {}
  }
  return cloudAuthBase.replaceFirst(RegExp(r'/$'), '');
}

class RoomApiException implements Exception {
  RoomApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'RoomApiException($statusCode): $message';
}

class RoomClient {
  RoomClient({required this.baseUrl, this.token, this.relay, http.Client? httpClient})
      : _http = httpClient ?? http.Client();

  /// e.g. `http://10.0.0.24:5000` — no trailing slash.
  final String baseUrl;
  final String? token;

  /// Non-null → every request goes through Brain's WS relay instead of the
  /// LAN socket. Used when the node is online but on a different network.
  final RoomRelay? relay;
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
    late http.Response resp;
    try {
      final r = relay;
      if (r != null) {
        // Brain relay: one POST carries the original verb/path/body over the
        // node's WS tunnel; Brain returns the node's status + body verbatim.
        var fullPath = path;
        if (query != null && query.isNotEmpty) {
          fullPath = '$path?${Uri(queryParameters: query).query}';
        }
        final inner = {'method': method, 'path': fullPath, 'body': body};
        final via = r.viaNode;
        final url = via == null
            ? '${r.brainBase}/v1/nodes/${r.deviceId}/api'
            : '${r.brainBase}/v1/nodes/$via/api';
        final payload = via == null
            ? inner
            : {'method': 'POST', 'path': '/v1/nodes/${r.deviceId}/api', 'body': inner};
        resp = await _http
            .post(
              Uri.parse(url),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': await r.authHeader(),
              },
              body: jsonEncode(payload),
            )
            .timeout(_timeout);
      } else {
        final uri = _uri(path, query);
        switch (method) {
          case 'GET':
            resp = await _http.get(uri, headers: _headers).timeout(_timeout);
          case 'POST':
            resp = await _http.post(uri, headers: _headers, body: jsonEncode(body ?? {})).timeout(_timeout);
          case 'PUT':
            resp = await _http.put(uri, headers: _headers, body: jsonEncode(body ?? {})).timeout(_timeout);
          case 'DELETE':
            resp = await _http.delete(uri, headers: _headers).timeout(_timeout);
          default:
            throw ArgumentError('unsupported method $method');
        }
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
  /// Link with the Brain session token — no node password needed. The node
  /// verifies the account owns this device via Brain `/v1/devices` and
  /// returns its local token. Used by the BLE auto-onboarding flow.
  Future<String> link(String brainToken) async {
    final resp = await _request('POST', '/api/v1/link', body: {'token': brainToken});
    final tok = resp['token'];
    if (tok is! String || tok.isEmpty) {
      throw RoomApiException(500, 'link response missing token');
    }
    return tok;
  }

  /// Anonymous liveness probe for the onboarding flow — no token required.
  /// In relay mode, probes the tunnel instead (200 = node answered).
  Future<bool> probe() async {
    try {
      final r = relay;
      if (r != null) {
        final resp = await _http
            .post(
              Uri.parse('${r.brainBase}/v1/nodes/${r.deviceId}/api'),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': await r.authHeader(),
              },
              body: jsonEncode({'method': 'GET', 'path': '/api/v1/health'}),
            )
            .timeout(const Duration(seconds: 8));
        return resp.statusCode == 200;
      }
      final resp = await _http.get(_uri('/api/v1/health'), headers: _headers).timeout(const Duration(seconds: 4));
      return resp.statusCode == 200 || resp.statusCode == 401;
    } catch (_) {
      return false;
    }
  }

  Future<String> login(String username, String password) async {
    final resp = await _request('POST', '/api/auth/login', body: {'username': username, 'password': password});
    final tok = resp['token'];
    if (tok is! String || tok.isEmpty) {
      throw RoomApiException(502, 'login did not return a token');
    }
    return tok;
  }

  // --- status -------------------------------------------------------------

  Future<Map<String, dynamic>> localization(Map<String, dynamic> body) => _request("POST", "/api/v1/localization", body: body);

  /// Opens (or releases) the radar preview stream that feeds `/api/v1/localization`.
  Future<void> radar(bool on) async {
    final descriptors = (await _request('GET', '/api/sensors', query: {'descriptors': '1'}))['descriptors'] as List? ?? [];
    final ids = descriptors.whereType<Map>().where((d) => d['modality'] == 'radar').map((d) => d['id'] as String);
    if (ids.isEmpty) throw RoomApiException(404, 'Room1 reports no radar sensor');
    for (final id in ids) {
      await _request('POST', '/api/sensors/${Uri.encodeComponent(id)}/${on ? 'start' : 'stop'}');
    }
  }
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

  /// Ingest one observation envelope (observation/v1) into the node's
  /// pipeline — the phone forwards pendant IMU windows this way; the node
  /// feeds `imu.window.v1` into the activity models and uplinks the rest.
  Future<Map<String, dynamic>> postObservation(Map<String, dynamic> obs) =>
      _request('POST', '/api/v1/observations', body: obs);

  Future<List<dynamic>> predictions({int limit = 50}) async {
    final resp = await _request('GET', '/api/v1/predictions', query: {'limit': '$limit'});
    return (resp['predictions'] as List?) ?? const [];
  }

  // --- task models (two-models-per-task switching + calibration) ----------

  /// {task: {active, models:[{id,...}]}, ..., latest: {...}}
  Future<Map<String, dynamic>> taskModels() => _request('GET', '/api/v1/task-models');

  /// Live per-direction signal + 6-zone occupancy snapshot.
  Future<Map<String, dynamic>> sensing() => _request('GET', '/api/v1/task-models/sensing');

  /// Decimated per-sector SNR series for the home timeline graph.
  Future<Map<String, dynamic>> sensingHistory({double windowS = 3600}) =>
      _request('GET', '/api/v1/task-models/sensing/history', query: {'window_s': windowS.toStringAsFixed(0)});

  /// Per-sector/per-zone occupied thresholds + near/far boundary.
  Future<Map<String, dynamic>> setThresholds(
          {Map<String, double>? sectors, Map<String, double?>? zones, double? rThM}) =>
      _request('PUT', '/api/v1/task-models/thresholds', body: {
        if (sectors != null) 'sectors': sectors,
        if (zones != null) 'zones': zones,
        if (rThM != null) 'r_th_m': rThM,
      });

  Future<Map<String, dynamic>> setActiveModel(String task, String model) =>
      _request('PUT', '/api/v1/task-models/active', body: {'task': task, 'model': model});

  Future<Map<String, dynamic>> calibrationStatus() => _request('GET', '/api/v1/task-models/calibration');

  Future<Map<String, dynamic>> calibrationStart(String kind, {List<String>? steps, List<String>? sources}) =>
      _request('POST', '/api/v1/task-models/calibration/start',
          body: {'kind': kind, if (steps != null) 'steps': steps, if (sources != null) 'sources': sources});

  Future<Map<String, dynamic>> calibrationStep(String label, String action) =>
      _request('POST', '/api/v1/task-models/calibration/step', body: {'label': label, 'action': action});

  Future<Map<String, dynamic>> calibrationFinish() => _request('POST', '/api/v1/task-models/calibration/finish');

  // --- AI -----------------------------------------------------------------

  Future<Map<String, dynamic>> chat(List<Map<String, String>> messages, {int maxTokens = 512}) =>
      _request('POST', '/api/v1/ai/chat', body: {'messages': messages, 'max_tokens': maxTokens});

  Future<Map<String, dynamic>> tts(String text) => _request('POST', '/api/v1/ai/tts', body: {'text': text});

  Future<Map<String, dynamic>> stt(String wavB64, {String? language}) =>
      _request('POST', '/api/v1/ai/stt', body: {'audio_b64': wavB64, if (language != null) 'language': language});

  // --- assistant (local LLM + JSON memory + timeline context) --------------

  /// Chat with the node's memory-backed assistant.
  Future<Map<String, dynamic>> assistantChat(String text, {int? maxTokens, bool? reflect}) => _request(
      'POST', '/api/v1/ai/assistant/chat',
      body: {'text': text, if (maxTokens != null) 'max_tokens': maxTokens, if (reflect != null) 'reflect': reflect});

  /// JSON memory doc (facts/people/preferences/summary/history/settings).
  Future<Map<String, dynamic>> assistantMemory() => _request('GET', '/api/v1/ai/assistant');

  /// Merge facts/people/preferences, replace summary, merge settings.
  Future<Map<String, dynamic>> putAssistantMemory(Map<String, dynamic> patch) =>
      _request('PUT', '/api/v1/ai/assistant', body: patch);

  Future<Map<String, dynamic>> clearAssistantMemory() => _request('DELETE', '/api/v1/ai/assistant/memory');

  // --- voice session (earbuds double-tap → local LLM) -----------------------

  Future<Map<String, dynamic>> voiceStatus() => _request('GET', '/api/v1/voice');
  Future<Map<String, dynamic>> voiceOpen({String deviceId = ''}) =>
      _request('POST', '/api/v1/voice/open', body: {'device_id': deviceId});
  Future<Map<String, dynamic>> voiceClose() => _request('POST', '/api/v1/voice/close');

  /// One voice turn: wav → transcript → reply → TTS audio.
  Future<Map<String, dynamic>> voiceTurn(String wavB64, {String? language, bool speak = true, String deviceId = ''}) =>
      _request('POST', '/api/v1/voice/turn', body: {
        'audio_b64': wavB64,
        'speak': speak,
        'device_id': deviceId,
        if (language != null) 'language': language
      });

  // --- tasks (drive-synced folders, Codex/local execution) ----------------

  Future<List<dynamic>> listTasks() async {
    final resp = await _request('GET', '/api/v1/tasks');
    return (resp['tasks'] as List?) ?? const [];
  }

  /// Full task list payload including the filesystem `root` the folders
  /// live under (mounted drive / sync target on the node).
  Future<Map<String, dynamic>> tasksInfo() => _request('GET', '/api/v1/tasks');

  /// Relocate the task root (e.g. onto a mounted drive). The node creates
  /// + write-probes the directory before persisting it.
  Future<Map<String, dynamic>> setTasksRoot(String path) => _request('PUT', '/api/v1/tasks/root', body: {'root': path});

  Future<Map<String, dynamic>> getTask(String id) => _request('GET', '/api/v1/tasks/$id');

  Future<Map<String, dynamic>> createTask(String title, String goal, {String route = 'auto'}) =>
      _request('POST', '/api/v1/tasks', body: {'title': title, 'goal': goal, 'route': route});

  Future<Map<String, dynamic>> runTask(String id) => _request('POST', '/api/v1/tasks/$id/run');

  Future<Map<String, dynamic>> cancelTask(String id) => _request('POST', '/api/v1/tasks/$id/cancel');

  Future<List<dynamic>> taskFiles(String id, {String sub = 'outputs'}) async {
    final resp = await _request('GET', '/api/v1/tasks/$id/files', query: {'sub': sub});
    return (resp['files'] as List?) ?? const [];
  }

  /// Shell-like turn inside the task folder (codex or local LLM).
  Future<Map<String, dynamic>> taskChat(String id, String text, {String route = 'auto'}) =>
      _request('POST', '/api/v1/tasks/$id/chat', body: {'text': text, 'route': route});

  Future<List<dynamic>> taskChatLog(String id) async {
    final resp = await _request('GET', '/api/v1/tasks/$id/chat');
    return (resp['entries'] as List?) ?? const [];
  }

  /// Upload a file into the task's inputs/ (name + raw bytes).
  Future<Map<String, dynamic>> taskUploadInput(String id, String name, List<int> bytes) =>
      _request('POST', '/api/v1/tasks/$id/inputs', body: {'name': name, 'data_b64': base64Encode(bytes)});

  /// Fetch a task file's contents (base64 in `data_b64`).
  Future<Map<String, dynamic>> taskFile(String id, String path) =>
      _request('GET', '/api/v1/tasks/$id/file', query: {'path': path});

  // --- integrations (Google Drive mount + filesystem browse) ----------------

  Future<Map<String, dynamic>> driveStatus() => _request('GET', '/api/v1/integrations/drive');

  /// Paste-token flow: `rclone authorize "drive"` output JSON → the node
  /// writes the remote + mounts it.
  Future<Map<String, dynamic>> driveAuthorize(String tokenJson) =>
      _request('POST', '/api/v1/integrations/drive/token', body: {'token': tokenJson});

  /// In-app consent flow: the app captures the auth code from Google's
  /// loopback redirect; the node exchanges it for the full token blob.
  Future<Map<String, dynamic>> driveAuthorizeCode(String code) =>
      _request('POST', '/api/v1/integrations/drive/code', body: {'code': code});

  Future<Map<String, dynamic>> driveMount() => _request('POST', '/api/v1/integrations/drive/mount');

  Future<Map<String, dynamic>> driveUnmount() => _request('POST', '/api/v1/integrations/drive/unmount');

  /// Scoped filesystem browse (home + /media + /mnt + mounts).
  Future<Map<String, dynamic>> fsList(String path) => _request('GET', '/api/v1/fs', query: {'path': path});

  // --- wearable enrollment (watch/earbuds via room1's BLE central) ---------

  /// Enroll a wearable the node's radio sees — address from `seen_now` in
  /// [bleDevices]; `kind` is `watch` or `earbuds`.
  Future<Map<String, dynamic>> bleEnroll(String address, {String? kind, String? name, String? person}) =>
      _request('POST', '/api/v1/ble/enroll', body: {
        'address': address,
        if (kind != null) 'kind': kind,
        if (name != null) 'name': name,
        if (person != null) 'person': person
      });

  // --- live node events (SSE /api/v1/stream) -------------------------------

  /// Subscribe to the node's event stream. `kinds` is an optional comma
  /// filter (e.g. `voice_session,voice_turn`); yields each event as
  /// `{kind, data}` — the `data:` payload decoded when it is JSON.
  ///
  /// The caller owns cancellation (`subscription.cancel()`); the stream
  /// reconnects are the caller's choice — this is a single attempt.
  Stream<RoomEvent> events({String kinds = ''}) async* {
    if (relay != null) {
      throw RoomApiException(0, 'event stream unavailable over Brain relay');
    }
    final req = http.Request(
        'GET',
        _uri('/api/v1/stream', {
          if (kinds.isNotEmpty) 'kind': kinds,
          if (token != null && token!.isNotEmpty) 'token': token!,
        }));
    req.headers.addAll({if (token != null && token!.isNotEmpty) 'Authorization': 'Bearer $token'});
    final resp = await _http.send(req);
    if (resp.statusCode != 200) {
      throw RoomApiException(resp.statusCode, 'event stream refused');
    }
    String? eventName;
    final dataBuf = StringBuffer();
    await for (final chunk in resp.stream.transform(utf8.decoder)) {
      for (final line in chunk.split('\n')) {
        final l = line.trimRight();
        if (l.startsWith('event:')) {
          eventName = l.substring(6).trim();
        } else if (l.startsWith('data:')) {
          dataBuf.write(l.substring(5).trim());
        } else if (l.isEmpty && eventName != null) {
          Map<String, dynamic> data = const {};
          try {
            final d = jsonDecode(dataBuf.toString());
            if (d is Map) data = Map<String, dynamic>.from(d);
          } catch (_) {}
          yield RoomEvent(eventName, data);
          eventName = null;
          dataBuf.clear();
        }
      }
    }
  }

  void dispose() => _http.close();
}

class RoomEvent {
  const RoomEvent(this.kind, this.data);

  final String kind;
  final Map<String, dynamic> data;

  @override
  String toString() => 'RoomEvent($kind, $data)';
}
