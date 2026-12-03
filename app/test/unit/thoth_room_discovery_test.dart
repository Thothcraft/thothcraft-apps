import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/devices/discovery/native_bluetooth_discoverer.dart';
import 'package:omi/thoth/room_ble.dart';

BlePeripheral p(String name, {List<String> uuids = const []}) =>
    BlePeripheral(uuid: 'AA:BB:CC:DD:EE:FF', name: name, rssi: -60, serviceUuids: uuids);

void main() {
  group('thoth room-node BLE discovery (ble-contract names)', () {
    for (final name in [
      'room1',            // legacy device_name default
      'thoth-node',       // contract: room node
      'thoth-room1',      // hostname form
      'thoth-april',      // provisioned thoth-<name> hostname
      'thoth-setup-a1b2c3'// unprovisioned provisioning-shim beacon
    ]) {
      test('matches "$name" by name', () {
        final peripheral = p(name);
        expect(NativeBluetoothDiscoverer.isSupportedPeripheral(peripheral), isTrue, reason: name);
        expect(NativeBluetoothDiscoverer.peripheralToDevice(peripheral).type, DeviceType.room1,
            reason: name);
        expect(RoomBle.isRoomPeripheral(peripheral), isTrue, reason: name);
      });
    }

    test('matches by commissioning service UUID when the name is absent/custom', () {
      final peripheral = p('My Device', uuids: const ['a0630100-01c4-4d1e-9b2f-0011778899aa']);
      expect(NativeBluetoothDiscoverer.isSupportedPeripheral(peripheral), isTrue);
      expect(RoomBle.isRoomPeripheral(peripheral), isTrue);
    });

    for (final name in [
      'thothWatch',    // watch — IMU source, not a room node
      'thothBuds',     // earbuds
      'thoth',         // necklace (pre-rename)
      'thothNecklace', // necklace (post-rename)
      'thoth-csi-rx',  // ESP32 CSI — hyphenated but not a room node
      'thoth-csi-zb',
      'AirPods Pro',
      'ELK-BLEDOM',
      '',
    ]) {
      test('rejects "$name"', () {
        final peripheral = p(name);
        expect(NativeBluetoothDiscoverer.isSupportedPeripheral(peripheral), isFalse, reason: name);
        expect(RoomBle.isRoomPeripheral(peripheral), isFalse, reason: name);
      });
    }
  });
}
