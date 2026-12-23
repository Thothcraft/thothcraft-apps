/// State for the Room1 device connection: how to reach the node on the LAN,
/// its live status, and the task-model (presence/zone/activity) selection.
///
/// The provider is lazy — polling starts when [startPolling] is called by the
/// Room tab and stops when it leaves the screen.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show NetworkInterface, InternetAddressType;

import 'package:flutter/foundation.dart';

import 'package:collection/collection.dart';
import 'package:http/http.dart' as http;

import 'package:omi/backend/http/shared.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/env/env.dart';
import 'package:omi/models/custom_stt_config.dart';
import 'package:omi/models/stt_provider.dart';
import 'package:omi/services/auth_service.dart';
import 'package:omi/services/devices.dart';
import 'package:omi/services/services.dart';
import 'package:omi/thoth/room_ble.dart';
import 'package:omi/thoth/room_client.dart';
import 'package:omi/thoth/saved_ble_peers.dart';
import 'package:omi/thoth/voice_turn_service.dart';
import 'package:omi/thoth/watch_link.dart';
import 'package:omi/utils/logger.dart';

class RoomProvider extends ChangeNotifier implements IDeviceServiceSubsciption {
  static const _hostKey = 'thothRoomHost';
  static const _portKey = 'thothRoomPort';
  static const _tokenKey = 'thothRoomToken';

  RoomClient? _client;
  VoiceTurnService? _voice;
  Timer? _poller;

  /// When set, all node traffic rides Brain's WS tunnel — the node is online
  /// but unreachable on the phone's LAN (different network). Cleared the
  /// moment a LAN endpoint answers again.
  RoomRelay? _relay;

  /// True while requests are going through Brain's WS relay, not the LAN.
  bool get usingRelay => _relay != null;

  String host = SharedPreferencesUtil().getString(_hostKey);
  int port = SharedPreferencesUtil().getInt(_portKey, defaultValue: 5000);
  String _token = SharedPreferencesUtil().getString(_tokenKey);

  RoomProvider() {
    try {
      // The pendant IMU forwarder posts through whichever client is live —
      // LAN-direct or Brain-relayed — and drops windows when unconfigured.
      ServiceManager.instance().imuForwarder.clientResolver = () => isConfigured ? client : null;
    } catch (_) {
      // ServiceManager uninitialized (unit tests) — forwarder stays clientless.
    }
    unawaited(SavedBlePeers.armAll());
    // Phone owns the watch while present — brainlink yields its central
    // link while our claim is fresh.
    WatchImuLink.instance.maintainClaim();
    final savedRoom = SavedBlePeers.roomId;
    if (savedRoom.isNotEmpty) {
      RoomBle.instance.onAutoReady = _onRoomAutoReady;
      RoomBle.instance.watchPeer(savedRoom);
    }
  }

  /// Native saved-reconnect linked the saved node in the background —
  /// if it's already on Wi-Fi, finish the LAN handoff with no taps.
  Future<void> _onRoomAutoReady(String uuid) async {
    if (connected || onboardStage == 'provisioning' || onboardStage == 'linking') return;
    try {
      bleProvisionStatus = await RoomBle.instance.status();
      final wifi = bleProvisionStatus['wifi'];
      if (wifi is Map && wifi['connected'] == true) {
        await _finishBleOnboard();
      } else {
        try {
          bleWifiNetworks = await RoomBle.instance.wifiNetworks();
        } catch (_) {
          bleWifiNetworks = const [];
        }
        _setStage('provision');
      }
    } catch (e) {
      Logger.debug('RoomProvider: auto-onboard failed: $e');
    }
  }

  bool connecting = false;
  bool connected = false;
  int _consecutiveFailures = 0;
  String? lastError;

  Map<String, dynamic> aiStatus = const {};
  Map<String, dynamic> taskModels = const {};
  Map<String, dynamic> calibrationStatus = const {};
  List<dynamic> predictions = const [];
  List<dynamic> tasks = const [];

  bool get isConfigured => host.isNotEmpty;
  String get baseUrl => 'http://$host:$port';
  String get token => _token;
  RoomClient get client => _client ??= RoomClient(baseUrl: baseUrl, token: _token, relay: _relay);

  /// All voice entry points share the phone's gateway connection.
  VoiceTurnService get voice {
    _voice = VoiceTurnService.instance;
    _voice!.attach(_relay == null && isConfigured ? client : null);
    return _voice!;
  }

  void _resetClient() {
    _client?.dispose();
    _client = null;
    final old = _voice;
    _voice = null;
    if (old != null) unawaited(old.stop());
  }

  /// Save host/port and probe the node. Throws [RoomApiException] on failure.
  Future<void> configure(String newHost, int newPort) async {
    connecting = true;
    lastError = null;
    notifyListeners();
    try {
      // Anonymous liveness probe — /api/v1/health is token-gated, so a
      // tokenless client must use probe() (tolerates 401), not health().
      final probe = RoomClient(baseUrl: 'http://$newHost:$newPort');
      final up = await probe.probe();
      probe.dispose();
      if (!up) {
        throw RoomApiException(502, 'node unreachable at $newHost:$newPort');
      }
      host = newHost.trim();
      port = newPort;
      await SharedPreferencesUtil().saveString(_hostKey, host);
      // saveInt — a saveString write read back via getInt is a type mismatch
      // and lands the key in the .corrupt- quarantine (port falls to 5000).
      await SharedPreferencesUtil().saveInt(_portKey, port);
      _relay = null;
      _resetClient();
      connected = true;
      unawaited(_syncThothStt());
    } on RoomApiException {
      connected = false;
      rethrow;
    } finally {
      connecting = false;
      notifyListeners();
    }
  }

  /// thothcraft: route pendant transcription to the Edge Brain. STT/TTS/LLM
  /// all live on the brain — room1 carries no inference daemons — so the
  /// custom STT config always points at the brain's multipart
  /// POST /v1/chat/transcribe regardless of node reachability. A user-defined
  /// (non-thoth:) custom STT config is never overwritten.
  Future<void> _syncThothStt() async {
    try {
      final prefs = SharedPreferencesUtil();
      final existing = prefs.customSttConfig;
      if (existing.isEnabled && !(existing.identity ?? '').startsWith('thoth:')) {
        return;
      }
      final base = (Env.apiBaseUrl ?? '').replaceFirst(RegExp(r'/$'), '');
      final jwt = await getAuthHeader();
      if (base.isEmpty || jwt.isEmpty) return;
      final next = CustomSttConfig(
        provider: SttProvider.custom,
        url: '$base/v1/chat/transcribe',
        headers: {'Authorization': jwt},
        audioFieldName: 'file',
        identity: 'thoth:brain',
      );
      if (existing.sttConfigId != next.sttConfigId) {
        await prefs.saveCustomSttConfig(next);
      }
    } catch (e) {
      Logger.debug('thoth stt sync failed: $e');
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

  /// Forget the saved host — sends the Room tab back to BLE-first setup.
  /// Keeps the node token so a re-onboard to the same node just works.
  Future<void> resetSetup() async {
    host = '';
    connected = false;
    _relay = null;
    await SharedPreferencesUtil().saveString(_hostKey, '');
    unawaited(SavedBlePeers.forget(SavedBlePeers.roomIdKey));
    _resetClient();
    notifyListeners();
    await scanForRoom();
  }

  /// Direct token entry (user copies the node token from the dashboard).
  Future<void> setToken(String token) async {
    _token = token.trim();
    await SharedPreferencesUtil().saveString(_tokenKey, _token);
    _resetClient();
    await refresh();
  }

  bool _relinking = false;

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
      _consecutiveFailures = 0;
      connected = true;
      lastError = null;
    } on RoomApiException catch (e) {
      // Stale local token (node reinstalled, or one adopted from a Brain
      // device record) — re-mint it from the Brain session once.
      if (e.statusCode == 401 && !_relinking && _relay == null) {
        _relinking = true;
        try {
          await linkBrain();
          return;
        } catch (_) {
        } finally {
          _relinking = false;
        }
      }
      // A single dropped probe must not flap the UI — Wi-Fi hiccups
      // resolve in seconds; only a streak marks the node unreachable.
      if (++_consecutiveFailures >= 3) {
        connected = false;
        lastError = e.message;
      }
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
      _consecutiveFailures = 0;
      connected = true;
      // Reachable — keep the earbud voice-chat loop subscribed to node
      // events. Skipped under relay: SSE can't ride the request/response
      // tunnel, so the stream would just reconnect-spam.
      voice;
    } on RoomApiException {
      if (++_consecutiveFailures >= 3) {
        connected = false;
        bleDevices = const {};
      }
    } catch (_) {
      if (++_consecutiveFailures >= 3) {
        connected = false;
        bleDevices = const {};
      }
    }
    // Configured but unreachable — likely a stale host (.local doesn't
    // resolve on Android, or DHCP moved the IP). Cloud-announced LAN
    // endpoint first, then the /24 whoami sweep (works signed-out and
    // with no Brain), and BLE stays as the provisioning path.
    if (!connected && isConfigured && onboardStage == 'idle') {
      unawaited(_tryCloudDiscovery().then((ok) async {
        if (!ok) ok = await _trySubnetDiscovery();
        if (!ok) {
          unawaited(ServiceManager.instance().device.discover(timeout: 6));
        }
      }));
    }
    // Room unreachable → transcription falls back to Brain's cloud route.
    unawaited(_syncThothStt());
    notifyListeners();
  }

  /// Where Brain traffic goes: the edge's own URL while it answers, else the
  /// cloud `/v1/relay` — see [resolveBrainBase]. Cached for a minute so the
  /// 15s rediscovery loop doesn't re-probe every pass.
  String? _brainBaseCache;
  DateTime? _brainBaseCachedAt;

  Future<String> _brainBase() async {
    final cached = _brainBaseCache;
    final at = _brainBaseCachedAt;
    if (cached != null && at != null && DateTime.now().difference(at).inSeconds < 60) {
      return cached;
    }
    final resolved = await resolveBrainBase(
      edgeBase: Env.apiBaseUrl ?? '',
      cloudAuthBase: Env.authApiBaseUrl,
    );
    _brainBaseCache = resolved;
    _brainBaseCachedAt = DateTime.now();
    return resolved;
  }

  /// Cloud-announced path: the node heartbeats its LAN endpoint to Brain;
  /// /v1/devices flattens it to a top-level `local_api` = {host, port,
  /// token} on each device — connect directly. When the LAN endpoint is
  /// unreachable but the node reports `online`, its Brain WS tunnel still
  /// is — fall back to the relay so the room tab keeps working cross-LAN.
  /// BLE only matters for a node that never got Wi-Fi.
  /// Off-LAN: find this edge brain's node id in the cloud's device registry
  /// (the uplink paired it under the same account). Relay calls then nest
  /// through `POST /v1/nodes/{id}/api`.
  Future<String?> _edgeNodeId(String cloudBase) async {
    try {
      final res = await makeApiCall(
        url: '$cloudBase/v1/devices',
        headers: {'Authorization': await getAuthHeader()},
        body: '',
        method: 'GET',
        signOutOn401: false,
      );
      if (res == null || res.statusCode != 200) return null;
      final body = jsonDecode(res.body);
      final devices = body is Map ? body['devices'] : null;
      if (devices is! List) return null;
      String? fallback;
      for (final d in devices) {
        if (d is! Map) continue;
        final id = d['id'] as String?;
        if (id == null || id.isEmpty) continue;
        final type = '${d['device_type'] ?? d['type'] ?? ''}';
        final name = '${d['name'] ?? ''}'.toLowerCase();
        if (type == 'edge-brain' || name.contains('edge')) {
          if (d['online'] == true) return id;
          fallback ??= id;
        }
      }
      return fallback;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _tryCloudDiscovery() async {
    try {
      final base = await _brainBase();
      if (base.isEmpty) return false;
      final edgeBase = (Env.apiBaseUrl ?? '').replaceFirst(RegExp(r'/$'), '');
      final offLan = base != edgeBase;
      String? viaNode;
      dynamic res;
      if (!offLan) {
        res = await makeApiCall(
          url: '$base/v1/devices',
          headers: {'Authorization': await getAuthHeader()},
          body: '',
          method: 'GET',
          signOutOn401: false,
        );
      } else {
        viaNode = await _edgeNodeId(base);
        if (viaNode == null) return false;
        res = await makeApiCall(
          url: '$base/v1/nodes/$viaNode/api',
          headers: {
            'Authorization': await getAuthHeader(),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'method': 'GET', 'path': '/v1/devices', 'body': null}),
          method: 'POST',
          signOutOn401: false,
        );
      }
      if (res == null || res.statusCode != 200) return false;
      final body = jsonDecode(res.body);
      final devices = body is Map ? body['devices'] : null;
      if (devices is! List) return false;
      // Prefer a room-named node; any device publishing local_api qualifies.
      Map<dynamic, dynamic>? node;
      for (final d in devices) {
        if (d is! Map) continue;
        final api = d['local_api'];
        if (api is Map && (api['host'] as String? ?? '').isNotEmpty) {
          node ??= d;
          final name = (d['name'] as String? ?? '').toLowerCase();
          if (name.contains('room')) {
            node = d;
            break;
          }
        }
      }
      if (node == null) return false;
      final api = node['local_api'] as Map;
      final host = api['host'] as String;
      final port = (api['port'] as num?)?.toInt() ?? 5000;
      final token = (api['token'] as String? ?? '').trim();
      if (connected && host == this.host && port == this.port) return true;
      if (token.isNotEmpty) {
        _token = token;
        await SharedPreferencesUtil().saveString(_tokenKey, _token);
      }
      try {
        await configure(host, port);
        await refresh();
      } catch (_) {}
      if (connected) return true;
      // LAN route dead (node on a different network) but its Brain tunnel
      // is up — fall back to the WS relay so the room tab still works.
      if (node['online'] == true) {
        final deviceId = node['id'] as String?;
        if (deviceId != null && deviceId.isNotEmpty) {
          _relay = RoomRelay(
            brainBase: base,
            deviceId: deviceId,
            authHeader: getAuthHeader,
            viaNode: viaNode,
          );
          _resetClient();
          await refresh();
          if (connected) {
            unawaited(_syncThothStt());
            return true;
          }
          _relay = null;
          _resetClient();
        }
      }
      return connected;
    } catch (e) {
      Logger.debug('room cloud discovery failed: $e');
      return false;
    }
  }

  /// LAN fallback when the cloud path can't identify the node: sweep the
  /// phone's own /24 for the unauthenticated /api/v1/whoami endpoint —
  /// no mDNS, no BLE, works even on a stale Brain deploy. Batched and
  /// short-timeout so a cold sweep costs ~6s worst case.
  Future<bool> _trySubnetDiscovery() async {
    try {
      final addrs = <String>{};
      for (final iface in await NetworkInterface.list()) {
        for (final a in iface.addresses) {
          if (a.type == InternetAddressType.IPv4 && !a.isLoopback) {
            final parts = a.address.split('.');
            if (parts.length == 4) addrs.add(parts.sublist(0, 3).join('.'));
          }
        }
      }
      if (addrs.isEmpty) return false;
      for (final prefix in addrs) {
        final found = await _sweepPrefix(prefix);
        if (found == null) continue;
        final host = found['host'] as String;
        final port = (found['port'] as num?)?.toInt() ?? 5000;
        if (connected && host == this.host && port == this.port) return true;
        await configure(host, port);
        // Nodes that opt into LAN token share announce their local token on
        // whoami — adopt it directly; otherwise fall back to the Brain
        // session link swap (the same token /api/v1/link mints).
        final token = (found['token'] as String? ?? '').trim();
        if (token.isNotEmpty) {
          _token = token;
          await SharedPreferencesUtil().saveString(_tokenKey, _token);
          _resetClient();
          await refresh();
        } else {
          await linkBrain();
        }
        return connected;
      }
      return false;
    } catch (e) {
      Logger.debug('room subnet discovery failed: $e');
      return false;
    }
  }

  /// Sweep one /24 prefix for whoami; returns the first responder's
  /// announced endpoint ({host, port, token}) or null.
  Future<Map<String, dynamic>?> _sweepPrefix(String prefix) async {
    const batch = 48;
    final client = http.Client();
    try {
      for (var i = 1; i < 255; i += batch) {
        final futures = <Future<Map<String, dynamic>?>>[
          for (var j = i; j < i + batch && j < 255; j++) _probeWhoami(client, '$prefix.$j')
        ];
        final results = await Future.wait(futures);
        final hit = results.firstWhereOrNull((r) => r != null);
        if (hit != null) return hit;
      }
      return null;
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>?> _probeWhoami(http.Client client, String host) async {
    try {
      final res =
          await client.get(Uri.parse('http://$host:5000/api/v1/whoami')).timeout(const Duration(milliseconds: 1500));
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body);
      if (body is Map && body['service'] == 'thoth' && body['device_id'] != null) {
        return <String, dynamic>{'host': host, 'port': 5000, 'token': body['token']};
      }
    } catch (_) {}
    return null;
  }

  // --- BLE auto-onboarding -------------------------------------------------

  /// Nearby room nodes seen by the shared device discovery — the same
  /// scan stream that detects the pendant, so it never fights the radio.
  List<BtDevice> discoveredRooms = const [];

  bool _deviceSubscribed = false;
  Timer? _roomDiscoveryTimer;
  DateTime? _lastAutoAttempt;
  final _autoFailed = <String, DateTime>{};

  /// Keep the shared BLE discovery running until the node is connected,
  /// and wire [onDevices] so room1 auto-onboards when it advertises —
  /// the same "powered on means connected" path the pendant uses.
  void ensureDiscovery() {
    if (!_deviceSubscribed) {
      ServiceManager.instance().device.subscribe(this, this);
      _deviceSubscribed = true;
    }
    _roomDiscoveryTimer ??= Timer.periodic(const Duration(seconds: 15), (_) {
      if (!connected && onboardStage == 'idle') {
        unawaited(_rediscover());
      }
    });
    if (!connected && onboardStage == 'idle') {
      unawaited(_rediscover());
    }
  }

  /// One rediscovery pass: Brain-announced LAN endpoint (→ Brain relay if
  /// off-LAN) → /24 whoami sweep → BLE scan. Cloud works off-LAN, subnet
  /// needs no Brain at all, BLE stays for a node that never got Wi-Fi.
  bool _rediscovering = false;

  Future<void> _rediscover() async {
    if (_rediscovering) return;
    _rediscovering = true;
    try {
      if (await _tryCloudDiscovery()) return;
      if (await _trySubnetDiscovery()) return;
      await ServiceManager.instance().device.discover(timeout: 6);
    } finally {
      _rediscovering = false;
    }
  }

  @override
  void onDevices(List<BtDevice> devices) {
    final rooms = devices.where((d) => d.type == DeviceType.room1).toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
    final changed =
        rooms.length != discoveredRooms.length || rooms.any((r) => discoveredRooms.every((d) => d.id != r.id));
    discoveredRooms = rooms;
    // Auto-onboard the strongest nearby node — no taps, like the pendant.
    // A node that just failed (e.g. a stale ghost advert) is skipped for
    // 60s so a live node behind it still gets tried.
    if (rooms.isNotEmpty &&
        !connected &&
        (onboardStage == 'idle' || onboardStage == 'found' || onboardStage == 'done')) {
      final last = _lastAutoAttempt;
      if (last == null || DateTime.now().difference(last).inSeconds > 25) {
        _lastAutoAttempt = DateTime.now();
        _autoFailed.removeWhere((_, t) => DateTime.now().difference(t).inSeconds > 60);
        final target = rooms.firstWhere((r) => !_autoFailed.containsKey(r.id), orElse: () => rooms.first);
        unawaited(onboardBle(target).then((ok) {
          // Only a real connect failure counts — reaching 'provision'
          // (returns false but connected fine) must not skip the node.
          if (!ok && onboardStage == 'idle') _autoFailed[target.id] = DateTime.now();
        }));
      }
    }
    if (changed) notifyListeners();
  }

  @override
  void onStatusChanged(DeviceServiceStatus status) {}

  @override
  void onDeviceConnectionStateChanged(String deviceId, DeviceConnectionState state) {}

  /// Where the onboarding flow currently is — drives the setup UI.
  /// idle → scanning → found → connecting → provisioning | linking → done.
  String onboardStage = 'idle';
  String? onboardError;

  /// Last node-info read over BLE: {device_id, ip, port, ...}.
  Map<String, dynamic> bleNodeInfo = const {};

  /// Wi-Fi networks the node's radio sees (populated when the node isn't
  /// on Wi-Fi yet so the UI can offer a picker).
  List<dynamic> bleWifiNetworks = const [];

  /// Live provisioning status from the STATUS characteristic.
  Map<String, dynamic> bleProvisionStatus = const {};
  StreamSubscription<Map<String, dynamic>>? _bleStatusSub;

  void _setStage(String stage, [String? error]) {
    onboardStage = stage;
    onboardError = error;
    notifyListeners();
  }

  /// Run one shared discovery pass — results arrive via [onDevices].
  Future<List<BtDevice>> scanForRoom({int timeoutSeconds = 8}) async {
    _setStage('scanning');
    try {
      await ServiceManager.instance().device.discover(timeout: timeoutSeconds);
      _setStage(
          discoveredRooms.isEmpty ? 'idle' : 'found', discoveredRooms.isEmpty ? 'No room nodes found nearby' : null);
    } catch (e) {
      _setStage('idle', '$e');
    }
    return discoveredRooms;
  }

  /// Full auto-onboard for one discovered node:
  ///   connect → read status → already on Wi-Fi? link : wait for provision.
  /// On success `host`/`port`/`_token` are persisted and [connected] is true.
  Future<bool> onboardBle(BtDevice device) async {
    _setStage('connecting');
    _bleStatusSub?.cancel();
    _bleStatusSub = RoomBle.instance.statusStream.listen((s) {
      bleProvisionStatus = s;
      notifyListeners();
    });
    try {
      await RoomBle.instance.connect(device.id);
      // Persist + arm native auto-connect — the node now reconnects on
      // advert like the pendant, no scan needed.
      unawaited(SavedBlePeers.save(SavedBlePeers.roomIdKey, device.id));
      RoomBle.instance.watchPeer(device.id);
      bleProvisionStatus = await RoomBle.instance.status();
      final wifi = bleProvisionStatus['wifi'];
      final onWifi = wifi is Map && wifi['connected'] == true;
      if (onWifi) {
        return await _finishBleOnboard();
      }
      // Not on Wi-Fi — surface the network picker for provisioning. A
      // failed scan read must not abort the flow: the form can still be
      // filled manually from the phone's own SSID.
      try {
        bleWifiNetworks = await RoomBle.instance.wifiNetworks();
      } catch (e) {
        Logger.debug('RoomProvider: wifiNetworks read failed: $e');
        bleWifiNetworks = const [];
      }
      _setStage('provision');
      return false;
    } catch (e) {
      _setStage('idle', 'Could not connect: $e');
      await RoomBle.instance.disconnect();
      return false;
    }
  }

  /// Drop the node's saved Wi-Fi and reopen the credential form — the
  /// phone-side path for changing or disconnecting the node's network.
  Future<void> changeWifi() async {
    final id = SavedBlePeers.roomId;
    if (id.isEmpty) {
      _setStage('idle', 'no saved node');
      return;
    }
    _setStage('connecting');
    try {
      await RoomBle.instance.connect(id);
      try {
        await RoomBle.instance.forgetWifi();
      } catch (_) {}
      connected = false;
      try {
        bleWifiNetworks = await RoomBle.instance.wifiNetworks();
      } catch (_) {
        bleWifiNetworks = const [];
      }
      _setStage('provision');
    } catch (e) {
      _setStage('idle', 'Could not connect: $e');
    }
  }

  /// Push Wi-Fi credentials to a node that isn't on Wi-Fi yet, wait for it
  /// to come online, then finish onboarding. Returns true on success.
  Future<bool> provisionRoomWifi(String ssid, String psk, {bool hidden = false}) async {
    _setStage('provisioning');
    try {
      bleProvisionStatus = const {};
      await RoomBle.instance.provision(ssid, psk, hidden: hidden);
      // STATUS notifications carry {state, wifi}; poll the characteristic
      // too so a dropped notify can't stall the flow, and re-send the
      // credentials once if the write appears to have been dropped.
      final deadline = DateTime.now().add(const Duration(seconds: 75));
      var resent = false;
      var polls = 0;
      while (DateTime.now().isBefore(deadline)) {
        if (bleProvisionStatus['state'] == 'online') {
          return await _finishBleOnboard();
        }
        if (bleProvisionStatus['state'] == 'failed') {
          _setStage('provision',
              'Join failed: ${bleProvisionStatus['last_error'] ?? bleProvisionStatus['error'] ?? 'wrong password?'}');
          return false;
        }
        if (bleProvisionStatus['state'] == 'idle' && !resent) {
          resent = true;
          try {
            await RoomBle.instance.provision(ssid, psk, hidden: hidden);
          } catch (_) {}
        }
        await Future.delayed(const Duration(milliseconds: 500));
        if (++polls % 4 == 0) {
          try {
            bleProvisionStatus = await RoomBle.instance.status();
          } catch (_) {}
        }
      }
      _setStage('provision',
          'Timed out waiting for the node to join Wi-Fi (${bleProvisionStatus['last_error'] ?? bleProvisionStatus['state'] ?? 'no status'})');
      return false;
    } catch (e) {
      _setStage('provision', 'Provision write failed: $e');
      return false;
    }
  }

  /// Node is on Wi-Fi: read node-info for its LAN address, point the client
  /// at it, then link the Brain session for the local token.
  Future<bool> _finishBleOnboard() async {
    _setStage('linking');
    try {
      bleNodeInfo = await RoomBle.instance.nodeInfo();
      final ip = (bleNodeInfo['wifi'] is Map ? bleNodeInfo['wifi']['ip'] : bleNodeInfo['ip']) as String?;
      final nodePort = (bleNodeInfo['port'] as num?)?.toInt() ?? 5000;
      if (ip == null || ip.isEmpty) {
        _setStage('idle', 'Node is online but did not report an IP');
        return false;
      }
      await configure(ip, nodePort);
      // BLE node-info can carry the local token (lan.token_share nodes);
      // otherwise exchange the Brain session via /api/v1/link.
      final announced = (bleNodeInfo['token'] as String? ?? '').trim();
      if (announced.isNotEmpty) {
        _token = announced;
        await SharedPreferencesUtil().saveString(_tokenKey, _token);
        _resetClient();
        await refresh();
      } else {
        await linkBrain();
      }
      await RoomBle.instance.disconnect();
      _bleStatusSub?.cancel();
      _bleStatusSub = null;
      _setStage('done');
      return true;
    } catch (e) {
      _setStage('idle', 'Link failed: $e');
      await RoomBle.instance.disconnect();
      return false;
    }
  }

  /// Exchange the app's Brain session token for the node's local token
  /// (`POST /api/v1/link`) — the passwordless onboarding path.
  Future<void> linkBrain() async {
    final brainToken = await AuthService.instance.getIdToken();
    if (brainToken == null || brainToken.isEmpty) {
      throw StateError('Not signed in to Thothcraft');
    }
    lastError = null;
    try {
      _token = await client.link(brainToken);
      await SharedPreferencesUtil().saveString(_tokenKey, _token);
      _resetClient();
      await refresh();
    } on RoomApiException catch (e) {
      lastError = e.message;
      rethrow;
    }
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
  /// The node registry answers {options: {task: [ids]}, active: {task: id}};
  /// the older {task: {models: [{id}], active}} shape is still accepted.
  List<String> modelsFor(String task) {
    final options = taskModels['options'];
    if (options is Map && options[task] is List) {
      return [for (final m in options[task] as List) '$m'];
    }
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
    final active = taskModels['active'];
    if (active is Map && active[task] is String) return active[task] as String;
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
    _roomDiscoveryTimer?.cancel();
    if (_deviceSubscribed) {
      ServiceManager.instance().device.unsubscribe(this);
    }
    _client?.dispose();
    final old = _voice;
    _voice = null;
    if (old != null) unawaited(old.stop());
    super.dispose();
  }
}
