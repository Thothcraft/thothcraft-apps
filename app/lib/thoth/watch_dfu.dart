/// InfiniTime DFU client (thoth firmware updates over the watch's BLE link).
///
/// Mirrors tools/watch_dfu.py — InfiniTime's own DFU protocol, not Nordic
/// secure DFU (src/components/ble/DfuService.cpp):
///
///   service 00001530-1212-efde-1523-785feabcd123
///   control 00001531 (write + notify)   packet 00001532 (write-no-resp)
///
///   subscribe → PRN pacing request → StartDFU(app) → sizes packet →
///   (watch erases SPI flash, ~10-60s) → .dat init packet → InitDFUParameters
///   → ReceiveFirmwareImage → stream 20B packets, paused on PRN receipts →
///   ValidateFirmware → ActivateImageAndReset.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/bridges/ble_bridge.dart';
import 'package:omi/utils/logger.dart';
import 'package:omi/thoth/saved_ble_peers.dart';
import 'package:omi/thoth/watch_link.dart';
import 'package:omi/thoth/watch_update_check.dart';

class WatchDfu {
  WatchDfu._();
  static final WatchDfu instance = WatchDfu._();

  static const String svc = '00001530-1212-efde-1523-785feabcd123';
  static const String chControl = '00001531-1212-efde-1523-785feabcd123';
  static const String chPacket = '00001532-1212-efde-1523-785feabcd123';

  static const int opStart = 0x01;
  static const int opInit = 0x02;
  static const int opReceive = 0x03;
  static const int opValidate = 0x04;
  static const int opActivate = 0x05;
  static const int opPrn = 0x08;
  static const int opResponse = 0x10;
  static const int opPrnNotify = 0x11;
  static const int appImage = 0x04;

  static const int chunk = 20;
  static const int prnEvery = 25;

  static const String binAsset =
      'assets/firmware/pinetime-mcuboot-app-image-1.16.99.bin';
  static const String datAsset =
      'assets/firmware/pinetime-mcuboot-app-image-1.16.99.dat';

  final BleHostApi _api = BleHostApi();
  String? _uuid;
  VoidCallback? _disposer;

  /// Watches advertising InfiniTime + the DFU service nearby.
  Future<List<BlePeripheral>> scan({int timeoutSeconds = 8}) async {
    final found = <String, BlePeripheral>{};
    final removeListener = BleBridge.instance.addPeripheralDiscoveredListener((
      p,
    ) {
      final n = p.name.toLowerCase();
      if (n.contains('infin') ||
          n.contains('thothwatch') ||
          n.contains('thothcraft-watch') ||
          n.contains('pinetime') ||
          n.contains('dfu') ||
          p.serviceUuids.any((u) => u.toLowerCase() == svc)) {
        found[p.uuid] = p;
      }
    });
    try {
      // Unfiltered: match on the advertised name — the DFU service UUID
      // isn't always in the advert record.
      _api.startScan(timeoutSeconds, const []);
      await Future.delayed(Duration(seconds: timeoutSeconds));
      _api.stopScan();
    } finally {
      removeListener();
    }
    return found.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
  }

  /// Flash the bundled firmware to [uuid]. [onProgress] gets 0.0-1.0 and a
  /// stage label. The watch reboots into the new image on success.
  Future<void> flash(
    String uuid, {
    void Function(double progress, String stage)? onProgress,
  }) async {
    checkWatchTarget(uuid, SavedBlePeers.watchId);
    final image = (await rootBundle.load(binAsset)).buffer.asUint8List();
    final dat = (await rootBundle.load(datAsset)).buffer.asUint8List();
    void stage(String s, [double p = 0]) => onProgress?.call(p, s);

    // One persistent listener feeds a queue — notifications that arrive
    // between waits would be lost on `.first`-style subscriptions.
    final pending = <Uint8List>[];
    Completer<Uint8List>? waiter;
    final ready = Completer<void>();
    final linkDead = Completer<Exception>();

    checkWatchTarget(uuid, SavedBlePeers.watchId);
    if (_uuid != null)
      throw StateError('A watch update is already in progress.');
    _uuid = uuid;
    try {
      final link = WatchImuLink.instance;
      link.unwatchPeer();
      await _api.configureSavedReconnect(uuid, false);
      await link.disconnect();
      _disposer = BleBridge.instance.registerPeripheral(
        peripheralUuid: uuid,
        onDeviceReady: (_) {
          if (!ready.isCompleted) ready.complete();
        },
        onCharacteristicValue: (svcUuid, charUuid, value) {
          if (charUuid.toLowerCase() != chControl) return;
          final w = waiter;
          if (w != null && !w.isCompleted) {
            waiter = null;
            w.complete(value);
          } else {
            pending.add(value);
          }
        },
        onConnectionState: (connected, error) {
          if (!connected) {
            final e = Exception(
              error ??
                  (ready.isCompleted
                      ? 'link dropped mid-flash'
                      : 'connect failed'),
            );
            if (!linkDead.isCompleted) linkDead.complete(e);
            final w = waiter;
            if (w != null && !w.isCompleted) {
              waiter = null;
              w.completeError(e);
            }
          }
        },
      );

      Future<Uint8List> nextFrame(Duration timeout) {
        if (pending.isNotEmpty) {
          final f = pending.removeAt(0);
          return Future.value(f);
        }
        final w = Completer<Uint8List>();
        waiter = w;
        return w.future.timeout(
          timeout,
          onTimeout: () => throw TimeoutException('DFU notification timeout'),
        );
      }

      Future<void> write(
        String charUuid,
        List<int> bytes, {
        Duration? timeout,
      }) async {
        final fut = _api.writeCharacteristic(
          uuid,
          svc,
          charUuid,
          Uint8List.fromList(bytes),
        );
        // Native write completions can wedge on a dropped link — never hang.
        await fut.timeout(
          timeout ?? const Duration(seconds: 15),
          onTimeout: () =>
              throw TimeoutException('DFU write to $charUuid timed out'),
        );
      }

      Future<void> waitResp(int op, Duration timeout) async {
        final deadline = DateTime.now().add(timeout);
        while (true) {
          final left = deadline.difference(DateTime.now());
          if (left.isNegative) {
            throw TimeoutException('DFU response timeout for op $op');
          }
          final f = await nextFrame(left).timeout(
            left + const Duration(seconds: 1),
            onTimeout: () =>
                throw TimeoutException('DFU response timeout for op $op'),
          );
          if (f.length >= 3 && f[0] == opResponse && f[1] == op) {
            if (f[2] != 0x01) {
              throw StateError(
                'DFU op $op failed: 0x${f[2].toRadixString(16)}',
              );
            }
            return;
          }
        }
      }

      stage('connecting');
      await _api.manageDevice(uuid, false);
      await Future.any([ready.future, linkDead.future.then((e) => throw e)])
          .timeout(
            const Duration(seconds: 20),
            onTimeout: () => throw TimeoutException('watch connect timeout'),
          );
      stage('Checking watch battery');
      final battery = await _api
          .readCharacteristic(
            uuid,
            '0000180f-0000-1000-8000-00805f9b34fb',
            '00002a19-0000-1000-8000-00805f9b34fb',
          )
          .timeout(const Duration(seconds: 8));
      checkWatchBattery(battery);
      await _api
          .subscribeCharacteristic(uuid, svc, chControl)
          .timeout(
            const Duration(seconds: 15),
            onTimeout: () => throw TimeoutException('DFU subscribe timed out'),
          );

      Future<void> ctrl(List<int> bytes) => write(chControl, bytes);

      checkWatchTarget(uuid, SavedBlePeers.watchId);
      stage('starting dfu');
      await ctrl([opPrn, prnEvery]);
      await ctrl([opStart, appImage]);
      final sz = ByteData(12)
        ..setUint32(0, 0, Endian.little)
        ..setUint32(4, 0, Endian.little)
        ..setUint32(8, image.length, Endian.little);
      await write(chPacket, sz.buffer.asUint8List());

      stage('erasing flash');
      await waitResp(opStart, const Duration(seconds: 90));
      stage('init', 0.02);
      await write(chPacket, dat);
      await ctrl([opInit, 0x01]);
      await waitResp(opInit, const Duration(seconds: 15));
      await ctrl([opReceive]);

      stage('uploading', 0.05);
      var sent = 0;
      var sincePrn = 0;
      while (sent < image.length) {
        if (linkDead.isCompleted) throw await linkDead.future;
        final end = (sent + chunk).clamp(0, image.length);
        await write(
          chPacket,
          image.sublist(sent, end),
          timeout: const Duration(seconds: 10),
        );
        sent = end;
        if (sent >= image.length) break;
        await Future.delayed(const Duration(milliseconds: 4));
        if (++sincePrn >= prnEvery) {
          sincePrn = 0;
          // PRN receipt: [0x11, bytes_received u32le].
          while (true) {
            final f = await nextFrame(const Duration(seconds: 30));
            if (f.length == 5 && f[0] == opPrnNotify) {
              final got = ByteData.sublistView(f).getUint32(1, Endian.little);
              if (got != sent) {
                throw StateError('PRN mismatch: watch $got, sent $sent');
              }
              break;
            }
            if (f.length >= 3 && f[0] == opResponse) {
              throw StateError('unexpected DFU response mid-transfer: $f');
            }
          }
          onProgress?.call(0.05 + 0.9 * sent / image.length, 'uploading');
        }
      }
      await waitResp(opReceive, const Duration(seconds: 60));
      stage('validating', 0.97);
      await ctrl([opValidate]);
      await waitResp(opValidate, const Duration(seconds: 30));
      stage('activating', 0.99);
      await ctrl([opActivate]);
      stage('done — watch is rebooting', 1.0);
    } catch (e) {
      Logger.debug('WatchDfu: flash failed: $e');
      rethrow;
    } finally {
      waiter = null;
      pending.clear();
      await disconnect();
      WatchImuLink.instance.reconnectSavedWatch();
    }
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
}
