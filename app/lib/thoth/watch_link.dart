/// Direct phone→watch IMU link (thothcraft).
///
/// The watch connects to the PHONE (not room1): the app subscribes to its
/// motion characteristic and streams samples to [WatchCalibration], which
/// classifies them locally. No raw IMU leaves the phone — the only uplink is
/// the classified activity label (WatchActivityRelay), which keeps both the
/// phone radio and the watch's BLE link mostly idle.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show VoidCallback;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/bridges/ble_bridge.dart';
import 'package:omi/thoth/saved_ble_peers.dart';

class WatchImuLink {
  WatchImuLink._();
  static final WatchImuLink instance = WatchImuLink._();

  static const String motionService = '00030000-78fc-48fe-8e23-433b3a1942d0';
  static const String charRawMotion = '00030002-78fc-48fe-8e23-433b3a1942d0';
  static const String charMotionStamped = '00030003-78fc-48fe-8e23-433b3a1942d0';

  // Same binary milli-g scale the node uses (1 g = 1024).
  static const double _scale = 1024.0;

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

  int? _lastSeq;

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
    _disposer = _registerHandlers(uuid, ready);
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

  /// The shared peripheral handlers: motion notify → sample stream, drop →
  /// reset + re-arm. [ready] completes on first successful subscribe
  /// (explicit connect) or null for the auto-attach path.
  VoidCallback _registerHandlers(String uuid, Completer<void>? ready) {
    return BleBridge.instance.registerPeripheral(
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
          if (ready != null && !ready.isCompleted) ready.complete();
        } catch (e) {
          if (_uuid != uuid) return;
          _subscribed = false;
          error = '$e';
          if (ready != null && !ready.isCompleted) ready.completeError(e);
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
          _lastSeq = null;
          final failure = StateError(err ?? 'watch link dropped');
          error = '$failure';
          if (ready != null && !ready.isCompleted) ready.completeError(failure);
          // Re-arm native auto-reconnect — idempotent, and covers the case
          // where the saved-reconnect arm was dropped after a retry storm.
          unawaited(SavedBlePeers.arm(uuid));
        }
      },
    );
  }

  /// Watch a saved peer for native auto-connects — when the saved-reconnect
  /// machinery links the watch's advert, adopt the link and subscribe to
  /// motion so the phone keeps receiving IMU without a manual connect.
  void watchPeer(String uuid) {
    _peerWatchId = uuid;
    if (_uuid == uuid) return; // explicit connect owns it
    _peerWatchDisposer?.call();
    _peerWatchDisposer = BleBridge.instance.registerPeripheral(
      peripheralUuid: uuid,
      onDeviceReady: (_) {
        final id = _peerWatchId;
        if (id == null) return;
        unawaited(_autoAttach(id));
      },
      onConnectionState: (_, __) {},
    );
  }

  void unwatchPeer() {
    _peerWatchId = null;
    _peerWatchDisposer?.call();
    _peerWatchDisposer = null;
  }

  VoidCallback? _peerWatchDisposer;
  String? _peerWatchId;

  /// Adopt a link the native saved-reconnect already established — same
  /// post-connect setup as [connect] minus the GATT connect itself.
  Future<void> _autoAttach(String uuid) async {
    if (_uuid == uuid && _subscribed) return;
    _uuid = uuid;
    _disposer?.call();
    _disposer = _registerHandlers(uuid, null);
    _armClaim(uuid);
    try {
      final stamped = await _subscribeMotionWithRetry(uuid);
      if (_uuid != uuid) return;
      _stamped = stamped;
      _subscribed = true;
      error = null;
      _subscribedAt = DateTime.now();
      _armStallWatchdog();
    } catch (e) {
      _subscribed = false;
      error = '$e';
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
    _lastSeq = null;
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
    if (id.isEmpty) return;
    if (_claimTimer == null) _armClaim(id);
    watchPeer(id);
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
    unwatchPeer();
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
    _lastSeq = seq;
    _add(x, y, z);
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
  }
}
