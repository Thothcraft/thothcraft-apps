import 'dart:async';

import 'package:omi/backend/preferences.dart';
import 'package:omi/services/devices/connectors/device_connection.dart';
import 'package:omi/thoth/room_client.dart';
import 'package:omi/thoth/imu_outbox.dart';
import 'package:uuid/uuid.dart';
import 'package:omi/utils/logger.dart';

/// thothcraft: windows the pendant's 6-axis IMU stream into
/// ``imu.window.v1`` observations and posts them to room1
/// (``POST /api/v1/observations`` — rides the Brain relay when the node
/// is off-LAN). The node fuses these windows with the watch's own IMU
/// into per-subject + fused activity predictions.
///
/// The ``subject`` carries the wear mode — the pendant can be worn as a
/// necklace or strapped to the wrist like a watch — so room1 calibrates
/// each orientation independently.
class PendantImuForwarder {
  /// Injected by RoomProvider — returns the current RoomClient (LAN
  /// direct or Brain-relayed), or null when no node is configured.
  RoomClient? Function()? clientResolver;

  StreamSubscription<List<int>>? _notify;
  StreamSubscription<List<double>>? _samples;
  DeviceConnection? _connection;

  final List<double> _xs = [];
  final List<double> _ys = [];
  final List<double> _zs = [];
  DateTime? _windowStart;
  late final ImuOutbox _outbox = ImuOutbox((obs) async {
    final client = clientResolver?.call();
    if (client == null) throw StateError('Room node unavailable');
    await client.postObservation(obs).timeout(const Duration(seconds: 15));
  });

  static const int _minSamples = 16;
  static const int _windowMs = 2500;
  static const int _maxSamples = 256;

  bool get attached => _connection != null;

  /// Subscribe the pendant's IMU notify + parsed-sample stream.
  /// Idempotent — a fresh attach replaces any previous session.
  Future<void> attach(DeviceConnection connection) async {
    detach();
    _connection = connection;
    _notify = await connection.getAccelListener();
    if (_notify == null) {
      _connection = null;
      return;
    }
    _samples = connection.imuSampleStream
        .listen(_onSample, onError: (Object e) => Logger.debug('imu forwarder stream error: $e'));
  }

  void detach() {
    _samples?.cancel();
    _samples = null;
    _notify?.cancel();
    _notify = null;
    _connection = null;
    _windowStart = null;
    _xs.clear();
    _ys.clear();
    _zs.clear();
    _outbox.clear();
  }

  void _onSample(List<double> s) {
    if (s.length < 3 || !s.take(3).every((v) => v.isFinite) || s.take(3).every((v) => v == 0)) return;
    _windowStart ??= DateTime.now();
    _xs.add(s[0]);
    _ys.add(s[1]);
    _zs.add(s[2]);
    if (_xs.length > _maxSamples) {
      // Notification burst faster than we can ship — drop the oldest.
      _xs.removeAt(0);
      _ys.removeAt(0);
      _zs.removeAt(0);
    }
    final elapsed = DateTime.now().difference(_windowStart!).inMilliseconds;
    if (_xs.length >= _minSamples && elapsed >= _windowMs) {
      _flush();
    }
  }

  void _flush() {
    final n = _xs.length;
    final spanMs = DateTime.now().difference(_windowStart!).inMilliseconds;
    final obs = <String, dynamic>{
      'schema': 'imu.window.v1',
      'observation_id': const Uuid().v4(),
      'timestamp': _windowStart!.millisecondsSinceEpoch / 1000.0,
      'source_id': 'phone:pendant',
      'subject': SharedPreferencesUtil().necklaceWearMode,
      'value': {
        'rate_hz': double.parse(((n - 1) / (spanMs / 1000.0)).toStringAsFixed(1)),
        'samples': n,
        'axes': {'x': List.of(_xs), 'y': List.of(_ys), 'z': List.of(_zs)},
      },
    };
    _windowStart = null;
    _xs.clear();
    _ys.clear();
    _zs.clear();
    _outbox.enqueue(obs);
  }
}
