/// Direct phone→watch IMU link (thothcraft).
///
/// The watch connects to the PHONE (not room1): the app subscribes to its
/// motion characteristic, windows the x/y/z samples into `imu.window.v1`
/// evidence, and posts it to the edge brain (`POST /v1/context/evidence`).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/bridges/ble_bridge.dart';
import 'package:omi/thoth/imu_outbox.dart';
import 'package:omi/thoth/saved_ble_peers.dart';
import 'package:uuid/uuid.dart';

class WatchImuLink {
  WatchImuLink._();
  static final WatchImuLink instance = WatchImuLink._();

  static const String motionService = '00030000-78fc-48fe-8e23-433b3a1942d0';
  static const String charRawMotion = '00030002-78fc-48fe-8e23-433b3a1942d0';
  static const String charMotionStamped = '00030003-78fc-48fe-8e23-433b3a1942d0';

  // Same binary milli-g scale the node uses (1 g = 1024).
  static const double _scale = 1024.0;
  static const int _minSamples = 16;
  static const int _windowMs = 2500;

  final BleHostApi _api = BleHostApi();

  /// Raw accel samples (g) as they arrive — consumers (calibration,
  /// on-phone prediction) window this independently of the brain uplink.
  final _sampleController = StreamController<Map<String, double>>.broadcast();
  Stream<Map<String, double>> get sampleStream => _sampleController.stream;

  String? _uuid;
  void Function()? _disposer;
  bool _stamped = false;
  bool _subscribed = false;

  /// Phone↔brain watch-claim: single-connection wearables can be held by one
  /// central, and the brain's brainlink daemon keeps reclaiming the watch —
  /// blocking this phone link. While the phone wants the watch it posts a
  /// short-lived claim; brainlink yields while the claim is fresh and takes
  /// the watch back when it expires (phone away / app dead).
  static const _claimTtl = 90;
  static const _claimEvery = Duration(seconds: 30);
  Timer? _claimTimer;

  final List<double> _xs = [];
  final List<double> _ys = [];
  final List<double> _zs = [];
  DateTime? _windowStart;
  late final ImuOutbox _outbox = ImuOutbox(_postEvidence);
  int? _lastSeq;
  int? _firstTick;
  int? _lastTick;
  int _dropped = 0;

  // Stall watchdog: an enabled motion CCCD streams continuously — several
  // seconds of silence means a wedged notify path or a half-open link, both
  // of which produce no disconnect event. Detect + recover.
  static const Duration _stallWindow = Duration(seconds: 8);
  static const Duration _stallCheckEvery = Duration(seconds: 4);
  static const Duration _minKickInterval = Duration(seconds: 60);
  DateTime? _lastSampleAt;
  DateTime? _subscribedAt;
  DateTime? _lastStallAt;
  DateTime? _lastKickAt;
  Timer? _stallTimer;

  String? error;
  bool get connected => _subscribed;
  String? get peripheralUuid => _uuid;
  DateTime? get lastSampleAt => _lastSampleAt;

  /// Explicitly selected finding via PineTime's existing Alert Notification Service.
  Future<void> showThoth(String text) async {
    final uuid = _uuid;
    if (uuid == null || !connected) throw StateError('Watch not connected');
    final bytes = <int>[0, 1, 0];
    for (final rune in ('Thoth: $text').runes) {
      final encoded = utf8.encode(String.fromCharCode(rune));
      if (bytes.length + encoded.length > 120) break;
      bytes.addAll(encoded);
    }
    await _api.writeCharacteristic(uuid, '00001811-0000-1000-8000-00805f9b34fb',
      '00002a46-0000-1000-8000-00805f9b34fb', Uint8List.fromList(bytes));
  }

  /// Connect + subscribe motion notifications on [uuid].
  Future<void> connect(String uuid) async {
    await disconnect();
    error = null;
    _uuid = uuid;
    _armClaim(uuid);
    final ready = Completer<void>();
    _disposer = BleBridge.instance.registerPeripheral(
      peripheralUuid: uuid,
      onDeviceReady: (_) async {
        try {
          final stamped = await _subscribeMotionWithRetry(uuid);
          if (_uuid != uuid) return;
          _stamped = stamped;
          _subscribed = true;
          error = null;
          // Baseline for the stall watchdog — a subscription that never
          // delivers must count as stalled too, not exempt by "no samples".
          _subscribedAt = DateTime.now();
          _armStallWatchdog();
          if (!ready.isCompleted) ready.complete();
        } catch (e) {
          if (_uuid != uuid) return;
          _subscribed = false;
          error = '$e';
          if (!ready.isCompleted) ready.completeError(e);
        }
      },
      onCharacteristicValue: (svc, ch, value) {
        if (ch.toLowerCase() == charMotionStamped) {
          _onStamped(value);
        } else if (ch.toLowerCase() == charRawMotion && !_stamped) {
          _onRaw(value);
        }
      },
      onConnectionState: (isConnected, err) {
        if (!isConnected) {
          _subscribed = false;
          _stamped = false;
          _lastSampleAt = null;
          _subscribedAt = null;
          _resetWindow();
          final failure = StateError(err ?? 'watch link dropped');
          error = '$failure';
          if (!ready.isCompleted) ready.completeError(failure);
          // Re-arm native auto-reconnect — idempotent, and covers the case
          // where the saved-reconnect arm was dropped after a retry storm.
          unawaited(SavedBlePeers.arm(uuid));
        }
      },
    );
    try {
      await Future.wait<void>([
        ready.future,
        _api.manageDevice(uuid, false),
      ], eagerError: true).timeout(const Duration(seconds: 20));
      // Persist + arm native auto-connect: next advert links instantly.
      unawaited(SavedBlePeers.save(SavedBlePeers.watchIdKey, uuid));
    } catch (e) {
      error = '$e';
      await disconnect();
      rethrow;
    }
  }

  /// Subscribe motion notifications — the thoth-fork stamped stream
  /// carries tick+seq; fall back to the stock RawMotion char.
  Future<bool> _subscribeMotion(String uuid) async {
    try {
      await _api.subscribeCharacteristic(uuid, motionService, charMotionStamped);
      return true;
    } catch (_) {
      await _api.subscribeCharacteristic(uuid, motionService, charRawMotion);
      return false;
    }
  }

  /// Service discovery can lag device-ready by a beat on reconnect — retry
  /// briefly before declaring the link dead.
  Future<bool> _subscribeMotionWithRetry(String uuid) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) await Future.delayed(const Duration(milliseconds: 750));
      try {
        return await _subscribeMotion(uuid);
      } catch (e) {
        lastError = e;
      }
      if (_uuid != uuid) throw StateError('watch link replaced');
    }
    throw lastError ?? StateError('motion subscribe failed');
  }

  void _armStallWatchdog() {
    _stallTimer?.cancel();
    _stallTimer = Timer.periodic(_stallCheckEvery, (_) => _checkStall());
  }

  Future<void> _checkStall() async {
    if (!_subscribed || _uuid == null) return;
    final last = _lastSampleAt ?? _subscribedAt;
    if (last == null) return; // subscribed moments ago, nothing yet — grace
    final now = DateTime.now();
    if (now.difference(last) < _stallWindow) {
      _lastStallAt = null;
      return;
    }
    // A stall seen on a previous check means the CCCD refresh below already
    // ran once without restoring flow — escalate to a link rebuild.
    final continuing = _lastStallAt != null;
    _lastStallAt = now;
    final uuid = _uuid!;
    // First recourse: re-enable the notification (CCCD refresh fixes most
    // silent notify stalls on this firmware).
    try {
      final stamped = await _subscribeMotion(uuid);
      if (_uuid != uuid) return;
      _stamped = stamped;
    } catch (_) {}
    if (continuing &&
        (_lastKickAt == null || now.difference(_lastKickAt!) > _minKickInterval)) {
      _lastKickAt = now;
      try {
        await _api.unmanageDevice(uuid);
      } catch (_) {}
      unawaited(SavedBlePeers.arm(uuid));
    }
  }

  Future<void> disconnect() async {
    _disposer?.call();
    _disposer = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    final uuid = _uuid;
    _uuid = null;
    _claimTimer?.cancel();
    _claimTimer = null;
    if (uuid != null) unawaited(postWearableClaim(uuid, 0));
    _subscribed = false;
    _stamped = false;
    _resetWindow();
    _outbox.clear();
    _lastSampleAt = null;
    _subscribedAt = null;
    _lastStallAt = null;
    _lastKickAt = null;
    if (uuid != null) {
      try {
        await _api.unmanageDevice(uuid);
      } catch (_) {}
    }
  }

  /// App-lifecycle claim: while a saved watch peer exists the phone wants
  /// the link whenever it's near — arm the heartbeat even before/without a
  /// live connection so brainlink releases the watch for us.
  void maintainClaim() {
    final id = SavedBlePeers.watchId;
    if (id.isEmpty || _claimTimer != null) return;
    _armClaim(id);
  }

  void _armClaim(String device) {
    _claimTimer?.cancel();
    void fire() => unawaited(postWearableClaim(device, _claimTtl));
    fire();
    _claimTimer = Timer.periodic(_claimEvery, (_) => fire());
  }

  /// POST /v1/wearables/claim — best effort; off-LAN it just fails, which is
  /// correct (out of BLE range means nothing to claim anyway).
  static Future<void> postWearableClaim(String device, int ttlS,
      {Future<http.Response?> Function()? post}) async {
    final base = (Env.apiBaseUrl ?? '').replaceFirst(RegExp(r'/$'), '');
    if (base.isEmpty || device.isEmpty) return;
    final send = post ??
        () => makeApiCall(
              url: '$base/v1/wearables/claim',
              headers: const {'Content-Type': 'application/json'},
              method: 'POST',
              body: jsonEncode({'device': device, 'holder': 'phone', 'ttl_s': ttlS}),
              signOutOn401: false,
            );
    try {
      await send();
    } catch (_) {}
  }

  /// User-initiated unlink — drops the saved pairing and stops native
  /// auto-reconnect. [disconnect] alone keeps the watch armed.
  Future<void> unlink() async {
    final uuid = _uuid;
    await disconnect();
    await SavedBlePeers.forget(SavedBlePeers.watchIdKey);
    if (uuid != null) {
      try {
        await _api.configureSavedReconnect(uuid, false);
      } catch (_) {}
    }
  }

  void _onRaw(Uint8List v) {
    if (v.length < 6) return;
    final bd = ByteData.sublistView(v);
    _add(bd.getInt16(0, Endian.little) / _scale, bd.getInt16(2, Endian.little) / _scale,
        bd.getInt16(4, Endian.little) / _scale);
  }

  void _onStamped(Uint8List v) {
    // <hhhIB — x,y,z int16 + tick_ms u32 + seq u8
    if (v.length < 11) return;
    final bd = ByteData.sublistView(v);
    final x = bd.getInt16(0, Endian.little) / _scale;
    final y = bd.getInt16(2, Endian.little) / _scale;
    final z = bd.getInt16(4, Endian.little) / _scale;
    if (x == 0 && y == 0 && z == 0) return;
    final seq = bd.getUint8(10);
    if (_lastSeq == seq) return;
    if (_lastSeq != null) {
      final gap = (seq - _lastSeq! - 1) & 0xff;
      if (gap < 128) _dropped += gap;
    }
    _lastSeq = seq;
    _lastTick = bd.getUint32(6, Endian.little);
    _firstTick ??= _lastTick;
    _add(x, y, z);
  }

  void _resetWindow({bool resetSequence = true}) {
    _windowStart = null;
    _xs.clear();
    _ys.clear();
    _zs.clear();
    _firstTick = null;
    _lastTick = null;
    _dropped = 0;
    if (resetSequence) _lastSeq = null;
  }

  void _add(double x, double y, double z) {
    if (x == 0 && y == 0 && z == 0) return;
    _lastSampleAt = DateTime.now();
    _sampleController.add({
      'x': x,
      'y': y,
      'z': z,
      'ts': DateTime.now().millisecondsSinceEpoch / 1000.0,
    });
    _windowStart ??= DateTime.now();
    _xs.add(x);
    _ys.add(y);
    _zs.add(z);
    final elapsed = DateTime.now().difference(_windowStart!).inMilliseconds;
    if (_xs.length >= _minSamples && elapsed >= _windowMs) _flush();
  }

  static final http.Client _http = http.Client();

  void _flush() {
    final n = _xs.length;
    final windowStart = _windowStart!;
    final spanMs = DateTime.now().difference(windowStart).inMilliseconds;
    // EvidenceIn shape — POST /v1/context/evidence on the edge brain.
    final obs = <String, dynamic>{
      'key': 'imu.window.v1',
      'source_id': 'phone:watch',
      'device_id': _uuid ?? '',
      'external_id': 'phone:watch:${const Uuid().v4()}',
      'timestamp': windowStart.millisecondsSinceEpoch / 1000.0,
      'value': {
        'subject': 'watch',
        'rate_hz': double.parse(((n - 1) / (spanMs / 1000.0)).toStringAsFixed(1)),
        'samples': n,
        if (_firstTick != null) 'tick_ms': [_firstTick, _lastTick],
        if (_dropped > 0) 'dropped': _dropped,
        'axes': {'x': List.of(_xs), 'y': List.of(_ys), 'z': List.of(_zs)},
      },
    };
    _resetWindow(resetSequence: false);
    _outbox.enqueue(obs);
  }

  Future<void> _postEvidence(Map<String, dynamic> obs) async {
    final base = (Env.apiBaseUrl ?? '').replaceFirst(RegExp(r'/$'), '');
    if (base.isEmpty) throw StateError('Brain API unavailable');
    final jwt = await getAuthHeader();
    final resp = await _http.post(
      Uri.parse('$base/v1/context/evidence'),
      headers: {'Content-Type': 'application/json', if (jwt.isNotEmpty) 'Authorization': jwt},
      body: jsonEncode(obs),
    ).timeout(const Duration(seconds: 15));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw StateError('watch imu evidence ${resp.statusCode}');
    }
  }
}
