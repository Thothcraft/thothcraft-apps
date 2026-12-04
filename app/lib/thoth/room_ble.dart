/// Room1 BLE commissioning client (thoth.prov/v1).
///
/// Room1 advertises a vendor GATT service so the app can onboard it like
/// any other device — no hostname/mDNS needed (Android can't resolve
/// ``.local``):
///
///   scan (name "room*" or service UUID) → manageDevice → read NODE_INFO
///   ({ip, port}) → probe the HTTP API → link with the Brain session.
///   When the node isn't on Wi-Fi yet, STATUS/SCAN/CONFIGURE provision it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/bridges/ble_bridge.dart';
import 'package:omi/utils/logger.dart';

class RoomBle {
  RoomBle._();
  static final RoomBle instance = RoomBle._();

  static const String svc = 'a0630100-01c4-4d1e-9b2f-0011778899aa';
  static const String chConfigure = 'a0630101-01c4-4d1e-9b2f-0011778899aa';
  static const String chStatus = 'a0630102-01c4-4d1e-9b2f-0011778899aa';
  static const String chScan = 'a0630103-01c4-4d1e-9b2f-0011778899aa';
  static const String chDeviceId = 'a0630104-01c4-4d1e-9b2f-0011778899aa';
  static const String chNodeInfo = 'a0630105-01c4-4d1e-9b2f-0011778899aa';

  final BleHostApi _api = BleHostApi();

  String? _uuid;
  VoidCallback? _disposer;

  /// Status notifications (from the STATUS characteristic) while a
  /// provisioning write is in flight — {state, wifi: {connected, ssid, ip}}.
  final _statusCtl = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get statusStream => _statusCtl.stream;

  /// Room-node name/UUID match — ble-contract names are `room*`,
  /// `thoth-node`, `thoth-<hostname>` and the unprovisioned beacon
  /// `thoth-setup-<id6>`. Hyphenated `thoth-*` minus `thoth-csi-*` (ESP32)
  /// covers all of them; hyphen-less fleet names (thothWatch, thothBuds,
  /// thothNecklace) stay out. Mirrors `_isThothRoom` in
  /// native_bluetooth_discoverer.dart — keep in sync.
  static bool isRoomPeripheral(BlePeripheral p) {
    final n = p.name.toLowerCase();
    return n.startsWith('room') ||
        n.startsWith('thothcraft-room') ||
        (n.startsWith('thoth-') && !n.startsWith('thoth-csi')) ||
        p.serviceUuids.any((u) => u.toLowerCase() == svc);
  }

  /// Room nodes nearby — peripherals matching [isRoomPeripheral].
  Future<List<BlePeripheral>> scan({int timeoutSeconds = 8}) async {
    final found = <String, BlePeripheral>{};
    final removeListener = BleBridge.instance.addPeripheralDiscoveredListener((p) {
      if (isRoomPeripheral(p)) found[p.uuid] = p;
    });
    try {
      // Unfiltered scan: the node's 128-bit service UUID doesn't always
      // make it into the on-air advert (BlueZ can drop it for space), so
      // a UUID ScanFilter misses the node. The name check above is the
      // reliable match.
      _api.startScan(timeoutSeconds, const []);
      await Future.delayed(Duration(seconds: timeoutSeconds));
      _api.stopScan();
    } finally {
      removeListener();
    }
    final out = found.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
    return out;
  }

  /// Connect + discover services. Returns once the GATT tree is ready.
  Future<void> connect(String uuid, {Duration timeout = const Duration(seconds: 12)}) async {
    await disconnect();
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await _connectOnce(uuid, timeout);
        return;
      } catch (e) {
        lastError = e;
        Logger.debug('RoomBle: connect attempt ${attempt + 1} failed: $e');
        await disconnect();
        await Future.delayed(Duration(milliseconds: 600 * (attempt + 1)));
      }
    }
    // Native saved-reconnect may already hold a live link whose 'ready'
    // event fired before this completer registered — adopt it and verify
    // with a real read instead of failing.
    try {
      await attach(uuid);
      await status();
      return;
    } catch (_) {}
    throw lastError ?? StateError('room1 connect failed');
  }

  Future<void> _connectOnce(String uuid, Duration timeout) async {
    final ready = Completer<List<BleService>>();
    final failed = Completer<void>();
    _uuid = uuid;
    _disposer = BleBridge.instance.registerPeripheral(
      peripheralUuid: uuid,
      onDeviceReady: (services) {
        if (!ready.isCompleted) ready.complete(services);
      },
      onCharacteristicValue: (svcUuid, charUuid, value) {
        if (charUuid.toLowerCase() == chStatus) {
          try {
            _statusCtl.add(Map<String, dynamic>.from(jsonDecode(utf8.decode(value)) as Map));
          } catch (_) {}
        }
      },
      onConnectionState: (connected, error) {
        if (!connected && !failed.isCompleted && !ready.isCompleted) {
          failed.complete();
        }
      },
    );
    try {
      await _api.manageDevice(uuid, false);
      final services =
          await ready.future.timeout(timeout, onTimeout: () => throw TimeoutException('room1 connect timed out'));
      final hasSvc = services.any((s) => s.uuid.toLowerCase() == svc);
      if (!hasSvc) {
        throw StateError('room1 commissioning service not found');
      }
      // Subscribe to status updates for the provisioning flow.
      try {
        await _api.subscribeCharacteristic(uuid, svc, chStatus);
      } catch (e) {
        Logger.debug('RoomBle: status subscribe failed: $e');
      }
    } catch (e) {
      await disconnect();
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _readJson(String charUuid) async {
    final uuid = _uuid;
    if (uuid == null) throw StateError('not connected');
    final data = await _api.readCharacteristic(uuid, svc, charUuid);
    return Map<String, dynamic>.from(jsonDecode(utf8.decode(data)) as Map? ?? const {});
  }

  /// {device_id, name, hostname, ip, port, version} — where the HTTP API is.
  Future<Map<String, dynamic>> nodeInfo() => _readJson(chNodeInfo);

  /// {state: idle|provisioning|online|failed, wifi: {...}, last_error}
  Future<Map<String, dynamic>> status() => _readJson(chStatus);

  /// [{ssid, signal, security}] — networks the node's radio sees.
  Future<List<dynamic>> wifiNetworks() async {
    final uuid = _uuid;
    if (uuid == null) throw StateError('not connected');
    final data = await _api.readCharacteristic(uuid, svc, chScan);
    return jsonDecode(utf8.decode(data)) as List? ?? const [];
  }

  /// Drop the node's saved Wi-Fi profile — state returns to idle and the
  /// node needs re-provisioning. Lets the phone change/drop Wi-Fi over BLE.
  Future<void> forgetWifi() async {
    final uuid = _uuid;
    if (uuid == null) throw StateError('not connected');
    await _api.writeCharacteristic(uuid, svc, chConfigure, utf8.encode('{"forget":true}'));
  }

  /// Queue Wi-Fi credentials on the node. Progress arrives on
  /// [statusStream] until `state == "online"` with a fresh `wifi.ip`.
  Future<void> provision(String ssid, String psk, {bool hidden = false}) async {
    final uuid = _uuid;
    if (uuid == null) throw StateError('not connected');
    final payload = utf8.encode(jsonEncode({'ssid': ssid, 'psk': psk, if (hidden) 'hidden': true}));
    await _api.writeCharacteristic(uuid, svc, chConfigure, payload);
  }

  /// Called when a saved peer becomes device-ready via native
  /// auto-connect (no explicit [connect] call). Set by RoomProvider.
  void Function(String uuid)? onAutoReady;

  VoidCallback? _peerWatchDisposer;
  String? _peerWatchId;

  /// Watch a saved peer for native auto-connects — when the saved-
  /// reconnect machinery links its advert, [attach] grabs the ready
  /// connection and fires [onAutoReady].
  void watchPeer(String uuid) {
    _peerWatchId = uuid;
    if (_uuid == uuid) return; // already managed by an explicit connect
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

  Future<void> _autoAttach(String uuid) async {
    if (_uuid != null) return;
    try {
      await attach(uuid);
      onAutoReady?.call(uuid);
    } catch (e) {
      Logger.debug('RoomBle: auto-attach $uuid failed: $e');
    }
  }

  /// Adopt a link native saved-reconnect already established — same
  /// post-connect setup as [connect] minus the GATT connect itself.
  Future<void> attach(String uuid) async {
    _uuid = uuid;
    _disposer?.call();
    _disposer = BleBridge.instance.registerPeripheral(
      peripheralUuid: uuid,
      onDeviceReady: (_) {},
      onCharacteristicValue: (svcUuid, charUuid, value) {
        if (charUuid.toLowerCase() == chStatus) {
          try {
            _statusCtl.add(Map<String, dynamic>.from(jsonDecode(utf8.decode(value)) as Map));
          } catch (_) {}
        }
      },
      onConnectionState: (connected, error) {},
    );
    try {
      await _api.subscribeCharacteristic(uuid, svc, chStatus);
    } catch (e) {
      Logger.debug('RoomBle: status subscribe failed: $e');
    }
    // Keep watching for later re-links.
    watchPeer(uuid);
  }

  Future<void> disconnect() async {
    _disposer?.call();
    _disposer = null;
    final uuid = _uuid;
    _uuid = null;
    if (uuid != null && uuid != _peerWatchId) {
      // Saved peers stay managed — native auto-reconnect keeps working.
      try {
        await _api.unmanageDevice(uuid);
      } catch (_) {}
    }
    if (_peerWatchId != null) watchPeer(_peerWatchId!);
  }
}
