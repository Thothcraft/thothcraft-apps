/// Direct phone→earbuds link (thothcraft).
///
/// Mirrors room1's PinebudsLink: the thothBuds expose the
/// ``thoth.wear/v1`` service (a06302xx) — STATUS/EVENT notifications and
/// a CONTROL write for session feedback, event mask, epoch sync, and the
/// live rename to "thothBuds". Status + gesture frames are forwarded to
/// room1 as wearable.status.v1 / wearable.gesture.v1 observations via
/// RoomProvider's client (LAN or Brain relay), so the buds stay useful
/// when the node's own BLE can't reach them.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/bridges/ble_bridge.dart';
import 'package:omi/services/services.dart';
import 'package:omi/utils/logger.dart';
import 'package:omi/thoth/voice_turn_service.dart';

class BudsLink {
  BudsLink._();
  static final BudsLink instance = BudsLink._();

  static const String _base = '-01c4-4d1e-9b2f-0011778899aa';
  static const String service = 'a0630200$_base';
  static const String charInfo = 'a0630201$_base';
  static const String charStatus = 'a0630202$_base';
  static const String charEvent = 'a0630203$_base';
  static const String charControl = 'a0630204$_base';
  static const String charDevName = '0000ffc4-0000-1000-8000-00805f9b34fb';
  static const String budsName = 'thothBuds';

  static const int _opSessionState = 0x01;
  static const int _opEpoch = 0x03;
  static const _sessionCodes = {'idle': 0, 'listening': 1, 'processing': 2, 'speaking': 3};
  static const _sessionStates = {0: 'idle', 1: 'listening', 2: 'processing', 3: 'speaking'};
  static const _sides = {1: 'left', 2: 'right'};
  static const _gestures = {1: 'single_tap', 2: 'double_tap', 3: 'triple_tap', 4: 'long_press'};

  final BleHostApi _api = BleHostApi();

  String? _uuid;
  void Function()? _disposer;
  bool _posting = false;

  String? error;
  Map<String, dynamic>? lastStatus;
  String? firmware;

  bool get connected => _uuid != null;
  String? get peripheralUuid => _uuid;

  /// Buds advertising the thoth.wear service or a buds-like name.
  Future<List<BlePeripheral>> scan({int timeoutSeconds = 8}) async {
    final found = <String, BlePeripheral>{};
    final removeListener = BleBridge.instance.addPeripheralDiscoveredListener((p) {
      final name = p.name.toLowerCase();
      if (name.contains('buds') || p.serviceUuids.any((u) => u.toLowerCase() == service)) {
        found[p.uuid] = p;
      }
    });
    try {
      _api.startScan(timeoutSeconds, const []);
      await Future.delayed(Duration(seconds: timeoutSeconds));
      _api.stopScan();
    } finally {
      removeListener();
    }
    return found.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
  }

  Future<void> connect(String uuid) async {
    await disconnect();
    error = null;
    lastStatus = null;
    _uuid = uuid;
    final ready = Completer<void>();
    _disposer = BleBridge.instance.registerPeripheral(
      peripheralUuid: uuid,
      onDeviceReady: (_) {
        if (!ready.isCompleted) ready.complete();
      },
      onCharacteristicValue: (svc, ch, value) {
        final c = ch.toLowerCase();
        if (c == charStatus) {
          _onStatus(value);
        } else if (c == charEvent) {
          _onEvent(value);
        }
      },
      onConnectionState: (isConnected, err) {
        if (!isConnected) {
          error = err ?? 'buds link dropped';
          _uuid = null;
        }
      },
    );
    try {
      await _api.manageDevice(uuid, false);
      await ready.future
          .timeout(const Duration(seconds: 20), onTimeout: () => throw TimeoutException('buds connect timeout'));
      try {
        await _api.subscribeCharacteristic(uuid, service, charStatus);
        await _api.subscribeCharacteristic(uuid, service, charEvent);
      } on Exception catch (e) {
        // A bud without the thoth.wear service (stock firmware, or the
        // unflashed TWS peer — its name syncs over TWS) still matches the
        // scan and connects; subscribing is where the missing service shows.
        if ('$e'.contains('CCCD')) {
          throw Exception('thoth.wear service not found — this bud is not '
              'running thothBuds firmware (its name may have TWS-synced '
              'from the flashed bud).');
        }
        rethrow;
      }
      // Same first-attach writes as the node: gateway epoch + the live
      // thothBuds rename (nv-persisted, TWS-syncs to the peer bud).
      if (!await _writeControl(_epochBytes())) throw StateError('Buds epoch write failed');
      try {
        await _api.writeCharacteristic(uuid, charDevName, charDevName, Uint8List.fromList(budsName.codeUnits));
      } catch (_) {}
    } catch (e) {
      error = '$e';
      await disconnect();
      rethrow;
    }
  }

  /// Voice-session feedback on the bud LEDs (idle/listening/processing/speaking).
  Future<bool> setSessionState(String state) async {
    final code = _sessionCodes[state];
    if (code == null || _uuid == null) return false;
    return _writeControl(Uint8List.fromList([_opSessionState, code]));
  }

  Future<void> disconnect() async {
    _disposer?.call();
    _disposer = null;
    final uuid = _uuid;
    _uuid = null;
    if (uuid != null) {
      try {
        await _api.unmanageDevice(uuid);
      } catch (_) {}
    }
  }

  Uint8List _epochBytes() {
    final bd = ByteData(9)
      ..setUint8(0, _opEpoch)
      ..setUint64(1, DateTime.now().millisecondsSinceEpoch, Endian.little);
    return bd.buffer.asUint8List();
  }

  Future<bool> _writeControl(Uint8List bytes) async {
    final uuid = _uuid;
    if (uuid == null) return false;
    try {
      await _api.writeCharacteristic(uuid, service, charControl, bytes);
      return true;
    } catch (e) {
      error = 'buds control write failed: $e';
      Logger.debug(error!);
      return false;
    }
  }

  void _onStatus(Uint8List v) {
    // <BIBBBB seq, tick_ms, batt_local, batt_peer, flags, session
    if (v.length < 9) return;
    final bd = ByteData.sublistView(v);
    final flags = bd.getUint8(7);
    final bl = bd.getUint8(5), bp = bd.getUint8(6);
    lastStatus = {
      'battery_pct': bl <= 100 ? bl : null,
      'peer_battery_pct': bp <= 100 ? bp : null,
      'tws_linked': (flags & 0x01) != 0,
      'a2dp_streaming': (flags & 0x02) != 0,
      'anc_on': (flags & 0x08) != 0,
      'charging': (flags & 0x10) != 0,
      'session': _sessionStates[bd.getUint8(8)] ?? 'unknown',
    };
    _emit({
      'schema': 'wearable.status.v1',
      'source_id': 'phone:buds',
      'subject': 'earbuds',
      'value': {...lastStatus!, 'kind': 'earbuds', 'model': 'pinebuds-pro'},
    });
  }

  void _onEvent(Uint8List v) {
    // <BIBBH seq, tick_ms, side, gesture, action
    if (v.length < 9) return;
    final bd = ByteData.sublistView(v);
    final gesture = bd.getUint8(6);
    final voice = VoiceTurnService.instance;
    if (gesture == 2) {
      if (voice.sessionOpen) {
        voice.interrupt();
      } else {
        unawaited(voice.open(source: 'mobile:pinebuds'));
      }
    } else if (gesture == 4 && voice.sessionOpen) {
      unawaited(voice.close());
    }
    _emit({
      'schema': 'wearable.gesture.v1',
      'source_id': 'phone:buds',
      'subject': 'earbuds',
      'value': {
        'side': _sides[bd.getUint8(5)],
        'gesture': _gestures[bd.getUint8(6)] ?? 'gesture_${bd.getUint8(6)}',
        'action_code': bd.getUint16(7, Endian.little),
        'thoth_action': bd.getUint16(7, Endian.little) >= 0x0010,
        'kind': 'earbuds',
        'model': 'pinebuds-pro',
      },
    });
  }

  // Serialized posts — gestures are discrete user actions, so they queue
  // (depth 4) instead of dropping while a status frame is in flight.
  final List<Map<String, dynamic>> _queue = [];

  void _emit(Map<String, dynamic> obs) {
    if (_queue.length >= 4) _queue.removeAt(0);
    _queue.add(obs);
    if (_posting) return;
    try {
      final client = ServiceManager.instance().imuForwarder.clientResolver?.call();
      if (client == null) {
        _queue.clear();
        return;
      }
      _posting = true;
      _drain(client);
    } catch (_) {
      _queue.clear();
    }
  }

  void _drain(dynamic client) {
    if (_queue.isEmpty) {
      _posting = false;
      return;
    }
    final obs = _queue.removeAt(0);
    client.postObservation(obs).catchError((Object e) {
      Logger.debug('buds obs post failed: $e');
      return <String, dynamic>{};
    }).whenComplete(() => _drain(client));
  }
}
