/// Wearable sensors: what each body device contributes and its live state.
///
/// - Necklace: audio (conversations) over the phone's BLE link + its
///   accelerometer (posture, chest motion) when the firmware exposes it.
/// - Earbuds: head-motion IMU + a voice-cue channel (listening / speaking
///   tones) driven through Room1.
/// - Watch: wrist IMU (stand/sit/sleep after calibration) + heart rate.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/thoth/buds_link.dart';
import 'package:omi/thoth/fleet.dart';
import 'package:omi/thoth/pages/activity_timeline_page.dart';
import 'package:omi/thoth/pages/calibration_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/thoth/watch_link.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

class WearablesPage extends StatefulWidget {
  const WearablesPage({super.key});

  @override
  State<WearablesPage> createState() => _WearablesPageState();
}

class _WearablesPageState extends State<WearablesPage> {
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => context.read<RoomProvider>().refreshFleet());
  }

  Map<String, dynamic>? _link(RoomProvider room, String kind) {
    final links = room.bleDevices['links'];
    if (links is! List) return null;
    for (final l in links) {
      if (l is Map && l['kind'] == kind) return Map<String, dynamic>.from(l);
    }
    return null;
  }

  Future<void> _voiceCue(RoomProvider room, Map<String, dynamic> link) async {
    final id = '${link['subject'] ?? link['device_id'] ?? ''}';
    try {
      await room.client.wearableSession(id, 'listening');
      await Future<void>.delayed(const Duration(seconds: 2));
      await room.client.wearableSession(id, 'idle');
      setState(() => _message = 'Played the listening cue on your earbuds');
    } catch (e) {
      setState(() => _message = 'Earbuds cue failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    final device = context.watch<DeviceProvider>();
    final necklace = device.connectedDevice;
    final necklaceOn = necklace != null && necklace.type != DeviceType.room1;
    final watch = _link(room, 'watch');
    final buds = _link(room, 'earbuds');
    // Phone-side BLE links stand in when Room1's central can't reach the
    // wearable — the phone relays its IMU/status through the node API.
    final watchOn = watch?['connected'] == true || WatchImuLink.instance.connected;
    final budsOn = buds?['connected'] == true || BudsLink.instance.connected;

    return Scaffold(
      appBar: AppBar(title: const Text('Wearable sensors')),
      body: RefreshIndicator(
        onRefresh: room.refreshFleet,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(OmiSpacing.md),
          children: [
            _SensorCard(
              role: FleetRole.necklace,
              connected: necklaceOn,
              rows: [
                ('Audio', necklaceOn ? 'Streaming conversations to this phone' : 'Connect to capture conversations'),
                ('Motion (IMU)', necklaceOn ? 'Chest motion + posture assist' : '—'),
                if (necklaceOn && device.batteryLevel > 0) ('Battery', '${device.batteryLevel}%'),
              ],
            ),
            _SensorCard(
              role: FleetRole.watch,
              connected: watchOn,
              rows: [
                (
                  'Motion (IMU)',
                  watchOn ? 'Wrist accelerometer → stand / sit / sleep' : 'Link via Room1 or the Watch page'
                ),
                ('Heart rate', watch?['connected'] == true ? 'Available on demand' : '—'),
                if (watch?['battery'] != null) ('Battery', '${watch!['battery']}%'),
              ],
              actions: [
                OutlinedButton(
                  onPressed: room.isConfigured ? () => routeToPage(context, const CalibrationPage()) : null,
                  child: const Text('Calibrate stand · sit · sleep'),
                ),
              ],
            ),
            _SensorCard(
              role: FleetRole.earbuds,
              connected: budsOn,
              rows: [
                ('Head motion (IMU)', budsOn ? 'Nod / turn / still' : 'Link via Room1 or the Earbuds page'),
                ('Audio', budsOn ? 'Private voice replies + listening cues' : '—'),
              ],
              actions: [
                if (buds?['connected'] == true)
                  OutlinedButton(onPressed: () => _voiceCue(room, buds!), child: const Text('Test voice cue')),
              ],
            ),
            const SizedBox(height: OmiSpacing.sm),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.timeline),
              label: const Text('Open activity timeline'),
              onPressed: () => routeToPage(context, const ActivityTimelinePage()),
            ),
            if (_message != null) ...[
              const SizedBox(height: OmiSpacing.md),
              Text(_message!, style: OmiType.footnote),
            ],
          ],
        ),
      ),
    );
  }
}

class _SensorCard extends StatelessWidget {
  const _SensorCard({required this.role, required this.connected, required this.rows, this.actions = const []});

  final FleetRole role;
  final bool connected;
  final List<(String, String)> rows;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: OmiSpacing.md),
      padding: const EdgeInsets.all(OmiSpacing.md),
      decoration: BoxDecoration(color: OmiColors.surface1, borderRadius: OmiRadius.lgAll),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          SizedBox(width: 28, height: 28, child: Image.asset(role.iconAsset, color: OmiColors.textPrimary)),
          const SizedBox(width: OmiSpacing.sm),
          Expanded(child: Text(role.label, style: OmiType.title3)),
          Text(connected ? 'Connected' : 'Not connected',
              style: OmiType.footnote.copyWith(
                  color: connected ? OmiColors.success : OmiColors.textSecondary, fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: OmiSpacing.sm),
        for (final (k, v) in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 130, child: Text(k, style: OmiType.footnote.copyWith(color: OmiColors.textSecondary))),
              Expanded(child: Text(v, style: OmiType.footnote)),
            ]),
          ),
        if (actions.isNotEmpty) ...[const SizedBox(height: OmiSpacing.sm), ...actions],
      ]),
    );
  }
}
