import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:ble_peripheral/ble_peripheral.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/thoth/room_provider.dart';

class LocalizationPage extends StatefulWidget {
  const LocalizationPage(this.room, {super.key});
  final RoomProvider room;
  @override
  State<LocalizationPage> createState() => _Localization();
}

class _Localization extends State<LocalizationPage> {
  static const service = 'a0630100-01c4-4d1e-9b2f-0011778899aa';
  static const wake = 'a0630106-01c4-4d1e-9b2f-0011778899aa';
  final fields = {
    'Room': 'Room1',
    'Width': '4',
    'Depth': '4',
    'Radar X': '0',
    'Radar Y': '0',
    'Height': '1.4',
    'Yaw °': '0',
    'Pitch °': '0',
    'Roll °': '0',
    'Point X': '',
    'Point Y': ''
  };
  Map data = {};
  String error = '', relay = 'Off', sent = '';
  bool busy = false, enabled = false, forwarding = false, radarOn = false;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    widget.room.client.radar(true).then((_) => radarOn = true, onError: (e) {
      if (mounted) setState(() => error = 'Radar did not start: $e');
    });
    timer = Timer.periodic(const Duration(milliseconds: 200), (_) => request('live'));
  }

  Future<void> request(String op) async {
    if (busy && op == 'live') return;
    while (busy && mounted) { await Future.delayed(const Duration(milliseconds: 50)); }
    if (!mounted) return;
    busy = true;
    try {
      final values = fields.values.toList();
      List<double> numbers(int a, int b) => values.sublist(a, b).map(double.parse).toList();
      final result = await widget.room.client.localization({
        'op': op,
        if (op == 'configure') ...{'room_id': values.first, 'dimensions_m': numbers(1, 3), 'pose': numbers(3, 9)},
        if (op == 'mark' || op == 'validate') 'point': numbers(9, 11)
      });
      if (mounted)
        setState(() {
          data = result;
          if (op != 'live') error = '';
        });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      busy = false;
    }
  }

  Future<void> forward() async {
    if (!enabled || forwarding) return;
    forwarding = true;
    try {
      final snapshot = await widget.room.client.localization({'op': 'live'});
      final event = snapshot['event'];
      if (event is! Map || event['id'] == sent) return;
      final base = (Env.apiBaseUrl ?? '').replaceFirst(RegExp(r'/$'), '');
      if (!enabled) return;
      final response = await makeApiCall(
          url: '$base/v1/local/timeline/observations',
          headers: {'Authorization': await getAuthHeader(), 'Content-Type': 'application/json'},
          body: jsonEncode({
            'observations': [event]
          }),
          method: 'POST',
          signOutOn401: false);
      if (response == null || response.statusCode ~/ 100 != 2)
        throw Exception('Brain rejected update (${response?.statusCode})');
      sent = event['id'];
      if (mounted) setState(() => relay = 'Delivered to Brain');
    } catch (e) {
      if (mounted) setState(() => relay = e.toString());
    } finally {
      forwarding = false;
    }
  }

  Future<void> toggle(bool on) async {
    try {
      if (!on) {
        enabled = false;
        await BlePeripheral.stopAdvertising();
        await BlePeripheral.clearServices();
        if (mounted) setState(() => relay = 'Off');
        return;
      }
      for (final p in [Permission.bluetoothAdvertise, Permission.bluetoothConnect]) {
        if (!await p.request().isGranted) throw Exception('Nearby devices permission required');
      }
      if (!mounted) return;
      await BlePeripheral.initialize();
      BlePeripheral.setAdvertisingStatusUpdateCallback((active, message) {
        if (mounted)
          setState(() {
            enabled = active;
            relay = message ?? (active ? 'Waiting for Room1' : 'Off');
          });
      });
      BlePeripheral.setWriteRequestCallback((device, id, offset, value) {
        if (id.toLowerCase() == wake && offset == 0 && value?.length == 1 && value?.first == 1) unawaited(forward());
        return null;
      });
      await BlePeripheral.clearServices();
      await BlePeripheral.addService(BleService(uuid: service, primary: true, characteristics: [
        BleCharacteristic(
            uuid: wake,
            properties: [CharacteristicProperties.write.index],
            permissions: [AttributePermissions.writeable.index])
      ]));
      if (mounted)
        await BlePeripheral.startAdvertising(
            services: [service],
            manufacturerData: ManufacturerData(manufacturerId: 65535, data: Uint8List.fromList([84, 67, 49])));
    } catch (e) {
      if (mounted) setState(() => relay = e.toString());
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    if (radarOn) unawaited(widget.room.client.radar(false).catchError((_) {}));
    if (enabled) unawaited(toggle(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Radar position')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SwitchListTile(
            title: const Text('Relay to Brain while open'), subtitle: Text(relay), value: enabled, onChanged: toggle),
        Text('${data['status'] ?? 'Connecting…'} • ${data['marks'] ?? 0} calibration points'),
        if (error.isNotEmpty) Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (data['dimensions_m'] != null)
          AspectRatio(
              aspectRatio: data['dimensions_m'][0] / data['dimensions_m'][1],
              child: Container(
                  color: Colors.blueGrey.withAlpha(45),
                  child: Stack(children: [
                    for (final t in data['tracks'])
                      Align(
                          alignment: Alignment(
                              2 * t['x'] / data['dimensions_m'][0] - 1.0, 1.0 - 2 * t['y'] / data['dimensions_m'][1]),
                          child: Text("${t['observed'] ? '●' : '○'} ${t['id']}"))
                  ]))),
        const Text('● confirmed position • metres • level radar only'),
        if (data['metrics'] != null) Text(jsonEncode(data['metrics'])),
        ExpansionTile(title: const Text('Room and radar pose'), children: [
          for (final k in fields.keys.take(9)) input(k),
          TextButton(onPressed: () => request('configure'), child: const Text('Save and reset calibration'))
        ]),
        const Text(
            'Capture the empty room first. Then stand alone at each marked point. Use new points for validation.'),
        for (final k in fields.keys.skip(9)) input(k),
        Wrap(children: [
          for (final e in {
            'background': 'Empty room',
            'mark': 'Mark point',
            'fit': 'Fit calibration',
            'validate': 'Validate stationary point'
          }.entries)
            TextButton(onPressed: () => request(e.key), child: Text(e.value))
        ])
      ]));
  Widget input(String k) => TextFormField(
      initialValue: fields[k], decoration: InputDecoration(labelText: k), onChanged: (v) => fields[k] = v);
}
