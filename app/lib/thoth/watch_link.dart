/// Direct phone→watch IMU link (thothcraft).
///
/// The pendant's fusion model expects a `watch` subject streaming
/// `imu.window.v1` — room1 normally produces that over its own BLE
/// central, but the phone can stand in when room1 is out of range:
/// scan for an InfiniTime/thoth watch, subscribe to its motion
/// characteristic, window the x/y/z samples, and post observations
/// through RoomProvider's client (LAN or Brain relay).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/bridges/ble_bridge.dart';
import 'package:omi/services/services.dart';
import 'package:omi/thoth/saved_ble_peers.dart';
import 'package:omi/utils/logger.dart';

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

  String? _uuid;
  void Function()? _disposer;
  bool _stamped = false;

  final List<double> _xs = [];
  final List<double> _ys = [];
  final List<double> _zs = [];
  DateTime? _windowStart;
  bool _posting = false;

  String? error;
  bool get connected => _uuid != null;
  String? get peripheralUuid => _uuid;

  /// Connect + subscribe motion notifications on [uuid].
  Future<void> connect(String uuid) async {
    await disconnect();
    error = null;
    _uuid = uuid;
    final linkDead = Completer<Exception>();
    final ready = Completer<void>();
    _disposer = BleBridge.instance.registerPeripheral(
      peripheralUuid: uuid,
      onDeviceReady: (_) {
        // Re-arm the notify on every link-up — native saved-reconnect
        // auto-connects later adverts and this registration stays live.
        unawaited(_subscribeMotion(uuid));
        if (!ready.isCompleted) ready.complete();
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
          if (!ready.isCompleted) ready.complete();
          if (!linkDead.isCompleted) {
            linkDead.complete(Exception(err ?? 'watch link dropped'));
          }
        }
      },
    );
    try {
      await _api.manageDevice(uuid, false);
      await ready.future
          .timeout(const Duration(seconds: 20), onTimeout: () => throw TimeoutException('watch connect timeout'));
      linkDead.future.then((e) => error = '$e').ignore();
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
  Future<void> _subscribeMotion(String uuid) async {
    try {
      await _api.subscribeCharacteristic(uuid, motionService, charMotionStamped);
      _stamped = true;
    } catch (_) {
      try {
        await _api.subscribeCharacteristic(uuid, motionService, charRawMotion);
      } catch (e) {
        Logger.debug('WatchImuLink: subscribe failed: $e');
      }
    }
  }

  Future<void> disconnect() async {
    _disposer?.call();
    _disposer = null;
    final uuid = _uuid;
    _uuid = null;
    _stamped = false;
    _windowStart = null;
    _xs.clear();
    _ys.clear();
    _zs.clear();
    if (uuid != null) {
      try {
        await _api.unmanageDevice(uuid);
      } catch (_) {}
    }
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
    _add(bd.getInt16(0, Endian.little) / _scale, bd.getInt16(2, Endian.little) / _scale,
        bd.getInt16(4, Endian.little) / _scale);
  }

  void _add(double x, double y, double z) {
    _windowStart ??= DateTime.now();
    _xs.add(x);
    _ys.add(y);
    _zs.add(z);
    final elapsed = DateTime.now().difference(_windowStart!).inMilliseconds;
    if (_xs.length >= _minSamples && elapsed >= _windowMs) _flush();
  }

  void _flush() {
    final n = _xs.length;
    final spanMs = DateTime.now().difference(_windowStart!).inMilliseconds;
    final obs = <String, dynamic>{
      'schema': 'imu.window.v1',
      'source_id': 'phone:watch',
      'subject': 'watch',
      'value': {
        'rate_hz': double.parse((n / (spanMs / 1000.0)).toStringAsFixed(1)),
        'samples': n,
        'axes': {'x': List.of(_xs), 'y': List.of(_ys), 'z': List.of(_zs)},
      },
    };
    _windowStart = null;
    _xs.clear();
    _ys.clear();
    _zs.clear();
    if (_posting) return;
    final client = _clientOrNull();
    if (client == null) return;
    _posting = true;
    client.postObservation(obs).catchError((Object e) {
      Logger.debug('watch imu post failed: $e');
      return <String, dynamic>{};
    }).whenComplete(() => _posting = false);
  }

  dynamic _clientOrNull() {
    try {
      return ServiceManager.instance().imuForwarder.clientResolver?.call();
    } catch (_) {
      return null;
    }
  }
}
