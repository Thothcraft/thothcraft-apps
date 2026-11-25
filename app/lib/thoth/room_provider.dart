/// State for the Room1 device connection: how to reach the node on the LAN,
/// its live status, and the task-model (presence/zone/activity) selection.
///
/// The provider is lazy — polling starts when [startPolling] is called by the
/// Room tab and stops when it leaves the screen.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/thoth/room_client.dart';
import 'package:omi/thoth/voice_turn_service.dart';

class RoomProvider extends ChangeNotifier {
  static const _hostKey = 'thothRoomHost';
  static const _portKey = 'thothRoomPort';
  static const _tokenKey = 'thothRoomToken';

  RoomClient? _client;
  VoiceTurnService? _voice;
  Timer? _poller;

  String host = SharedPreferencesUtil().getString(_hostKey);
  int port = SharedPreferencesUtil().getInt(_portKey, defaultValue: 5000);
  String _token = SharedPreferencesUtil().getString(_tokenKey);

  bool connecting = false;
  bool connected = false;
  String? lastError;

  Map<String, dynamic> aiStatus = const {};
  Map<String, dynamic> taskModels = const {};
  Map<String, dynamic> calibrationStatus = const {};
  List<dynamic> predictions = const [];
  List<dynamic> tasks = const [];

  bool get isConfigured => host.isNotEmpty;
  String get baseUrl => 'http://$host:$port';
  String get token => _token;
  RoomClient get client => _client ??= RoomClient(baseUrl: baseUrl, token: _token);

  /// Earbud voice-chat loop (SSE → mic → /voice/turn → TTS). Starts when the
  /// node is reachable; owned here so its lifetime matches the connection.
  VoiceTurnService get voice {
    if (_voice == null || _voiceClient != _client) {
      final old = _voice;
      _voice = VoiceTurnService(client);
      _voiceClient = _client;
      _voice!.start();
      if (old != null) unawaited(old.stop());
    }
    return _voice!;
  }

  RoomClient? _voiceClient;

  void _resetClient() {
    _client?.dispose();
    _client = null;
    final old = _voice;
    _voice = null;
    _voiceClient = null;
    if (old != null) unawaited(old.stop());
  }

  /// Save host/port and probe the node. Throws [RoomApiException] on failure.
  Future<void> configure(String newHost, int newPort) async {
    connecting = true;
    lastError = null;
    notifyListeners();
    try {
      final probe = RoomClient(baseUrl: 'http://$newHost:$newPort');
      await probe.health();
      probe.dispose();
      host = newHost.trim();
      port = newPort;
      await SharedPreferencesUtil().saveString(_hostKey, host);
      await SharedPreferencesUtil().saveString(_portKey, port.toString());
      _resetClient();
      connected = true;
    } on RoomApiException {
      connected = false;
      rethrow;
    } finally {
      connecting = false;
      notifyListeners();
    }
  }

  /// Brain portal login → node local token. Persisted on success.
  Future<void> login(String username, String password) async {
    lastError = null;
    notifyListeners();
    try {
      _token = await client.login(username, password);
      await SharedPreferencesUtil().saveString(_tokenKey, _token);
      _resetClient();
      await refresh();
    } on RoomApiException catch (e) {
      lastError = e.message;
      rethrow;
    }
  }

  /// Direct token entry (user copies the node token from the dashboard).
  Future<void> setToken(String token) async {
    _token = token.trim();
    await SharedPreferencesUtil().saveString(_tokenKey, _token);
    _resetClient();
    await refresh();
  }

  Future<void> refresh() async {
    try {
      final results = await Future.wait([
        client.taskModels(),
        client.aiStatus(),
        client.listTasks(),
        client.predictions(limit: 20),
        client.calibrationStatus(),
      ]);
      taskModels = results[0] as Map<String, dynamic>;
      aiStatus = results[1] as Map<String, dynamic>;
      tasks = results[2] as List<dynamic>;
      predictions = results[3] as List<dynamic>;
      calibrationStatus = results[4] as Map<String, dynamic>;
      connected = true;
      lastError = null;
    } on RoomApiException catch (e) {
      connected = false;
      lastError = e.message;
    }
    notifyListeners();
  }

  /// Wearables seen/linked by Room1 (`/api/v1/ble/devices`).
  Map<String, dynamic> bleDevices = const {};

  /// Light-weight fleet refresh for the home header: reachability + BLE
  /// wearable links only (the Room tab's [refresh] pulls the heavy state).
  Future<void> refreshFleet() async {
    if (!isConfigured) return;
    try {
      bleDevices = await client.bleDevices();
      connected = true;
      // Reachable — keep the earbud voice-chat loop subscribed to node events.
      voice;
    } on RoomApiException {
      connected = false;
      bleDevices = const {};
    } catch (_) {
      connected = false;
      bleDevices = const {};
    }
    notifyListeners();
  }

  void startPolling({Duration interval = const Duration(seconds: 10)}) {
    _poller?.cancel();
    if (!isConfigured) return;
    refresh();
    _poller = Timer.periodic(interval, (_) => refresh());
  }

  void stopPolling() {
    _poller?.cancel();
    _poller = null;
  }

  // --- task models ---------------------------------------------------------

  /// Registered model ids for a task (e.g. ['presence-snr@1','presence-occ-hier@2']).
  List<String> modelsFor(String task) {
    final spec = taskModels[task];
    if (spec is! Map) return const [];
    final models = spec['models'];
    if (models is! List) return const [];
    return [
      for (final m in models)
        if (m is Map && m['id'] is String) m['id'] as String,
    ];
  }

  String? activeModelFor(String task) {
    final spec = taskModels[task];
    if (spec is! Map) return null;
    return spec['active'] as String?;
  }

  /// Latest prediction dict for a task, from the registry's `latest` block
  /// (keys look like 'presence'|'zone'|'activity' depending on node version).
  Map<String, dynamic>? latestFor(String task) {
    final latest = taskModels['latest'];
    if (latest is! Map) return null;
    final v = latest[task];
    return v is Map<String, dynamic> ? v : null;
  }

  Future<void> setModel(String task, String model) async {
    await client.setActiveModel(task, model);
    await refresh();
  }

  // --- tasks ---------------------------------------------------------------

  Future<void> createTask(String title, String goal) async {
    await client.createTask(title, goal);
    await refresh();
  }

  Future<void> runTask(String id) async {
    await client.runTask(id);
    await refresh();
  }

  Future<void> cancelTask(String id) async {
    await client.cancelTask(id);
    await refresh();
  }

  @override
  void dispose() {
    _poller?.cancel();
    _client?.dispose();
    final old = _voice;
    _voice = null;
    if (old != null) unawaited(old.stop());
    super.dispose();
  }
}
