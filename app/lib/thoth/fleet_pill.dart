/// Home header pill for the Thothcraft fleet: one glyph per device role
/// (Room1, Necklace, Watch, Earbuds), lit when linked and dimmed when not.
/// Tapping opens the devices sheet with per-device status and setup.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/capture/connect.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/thoth/fleet.dart';
import 'package:omi/thoth/pages/activity_timeline_page.dart';
import 'package:omi/thoth/pages/digital_context_page.dart';
import 'package:omi/thoth/pages/files_page.dart';
import 'package:omi/thoth/buds_link.dart';
import 'package:omi/thoth/pages/earbuds_page.dart';
import 'package:omi/thoth/pages/necklace_page.dart';
import 'package:omi/thoth/pages/room1_device_page.dart';
import 'package:omi/thoth/pages/room_layout_page.dart';
import 'package:omi/thoth/pages/room_page.dart';
import 'package:omi/thoth/pages/watch_page.dart';
import 'package:omi/thoth/pages/wearables_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/thoth/watch_link.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';
import 'package:omi/widgets/header_circle_button.dart';

List<FleetMember> _watchFleet(BuildContext context) {
  final device = context.watch<DeviceProvider>();
  final room = context.watch<RoomProvider>();
  return computeFleet(
    connectedDevice: device.connectedDevice,
    pairedDevice: device.pairedDevice,
    roomConfigured: room.isConfigured,
    roomConnected: room.connected,
    roomBle: room.bleDevices,
    roomBleNearby: room.discoveredRooms.isNotEmpty,
    watchPhoneLinked: WatchImuLink.instance.connected,
    budsPhoneLinked: BudsLink.instance.connected,
  );
}

class FleetPill extends StatefulWidget {
  const FleetPill({super.key});

  @override
  State<FleetPill> createState() => _FleetPillState();
}

class _FleetPillState extends State<FleetPill> {
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final room = context.read<RoomProvider>();
      unawaited(room.refreshFleet());
      // Keep the shared BLE discovery running while room1 isn't
      // connected — it auto-onboards when it advertises, like the pendant.
      room.ensureDiscovery();
      _poll = Timer.periodic(const Duration(seconds: 30), (_) {
        unawaited(room.refreshFleet());
        room.ensureDiscovery();
      });
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fleet = _watchFleet(context);
    final linked = fleet.where((m) => m.isConnected).length;
    return Semantics(
      button: true,
      label: 'Devices, $linked of ${fleet.length} connected',
      excludeSemantics: true,
      child: GestureDetector(
        key: const Key('fleet_pill'),
        behavior: HitTestBehavior.opaque,
        onTap: () {
          OmiHaptics.selection();
          showFleetSheet(context);
        },
        child: Container(
          height: 36,
          margin: const EdgeInsets.symmetric(vertical: (kMinTapTarget - 36) / 2),
          padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.sm),
          decoration: BoxDecoration(color: OmiColors.surface1, borderRadius: OmiRadius.pillAll),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final m in fleet) ...[
                _FleetGlyph(member: m, size: 18),
                if (m != fleet.last) const SizedBox(width: 6),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _FleetGlyph extends StatelessWidget {
  const _FleetGlyph({required this.member, required this.size});

  final FleetMember member;
  final double size;

  @override
  Widget build(BuildContext context) {
    final on = member.isConnected;
    final nearby = member.link == FleetLink.nearby;
    return SizedBox(
      width: size + 4,
      height: size + 4,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: Opacity(
              opacity: on ? 1.0 : (nearby ? 0.6 : 0.3),
              child: Image.asset(member.role.iconAsset, color: OmiColors.textPrimary, fit: BoxFit.contain),
            ),
          ),
          if (on)
            Positioned(
              right: -1,
              bottom: -1,
              child: Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: OmiColors.success, shape: BoxShape.circle),
              ),
            ),
        ],
      ),
    );
  }
}

void openCompanionDevice(BuildContext context, String target) {
  final roles = FleetRole.values.where((role) => role.name == target);
  if (roles.isEmpty) {
    unawaited(showFleetSheet(context));
    return;
  }
  _FleetSheet._setUp(context, FleetMember(roles.first, FleetLink.notSetUp));
}

Future<void> showFleetSheet(BuildContext context) {
  return showOmiSheet<void>(
    context: context,
    title: 'Your Thothcraft devices',
    builder: (sheetContext) => const _FleetSheet(),
  );
}

class _FleetSheet extends StatelessWidget {
  const _FleetSheet();

  void _open(BuildContext context, FleetMember m) {
    Navigator.pop(context);
    if (m.link == FleetLink.notSetUp) {
      routeToPage(context, _TutorialScreen(member: m, onContinue: (ctx) => _setUp(ctx, m)));
      return;
    }
    _setUp(context, m);
  }

  static void _setUp(BuildContext context, FleetMember m) {
    switch (m.role) {
      case FleetRole.necklace:
        if (SharedPreferencesUtil().btDevice.id.isEmpty) {
          routeToPage(context, const ConnectDevicePage());
        } else {
          routeToPage(context, const NecklacePage());
        }
      case FleetRole.room1:
        final room = context.read<RoomProvider>();
        // Unconfigured → the BLE-first setup flow (scan → connect → link);
        // configured → the device screen.
        routeToPage(context, room.connected ? const Room1DevicePage() : const _RoomScreen());
      case FleetRole.watch:
        // The device page covers both paths: the phone-side link works
        // without Room1, and it links to Room1-side enrollment when the
        // node is reachable. The old setup page was a dead end without it.
        routeToPage(context, const WatchPage());
      case FleetRole.earbuds:
        routeToPage(context, const EarbudsPage());
    }
  }

  @override
  Widget build(BuildContext context) {
    final fleet = _watchFleet(context);
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Thothcraft works with any of these. Each one you add unlocks more.',
            style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.md),
          for (final m in fleet)
            Padding(
              padding: const EdgeInsets.only(bottom: OmiSpacing.sm),
              child: Material(
                color: OmiColors.surface1,
                shape: const RoundedRectangleBorder(borderRadius: OmiRadius.lgAll),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: Key('fleet_row_${m.role.name}'),
                  onTap: () => _open(context, m),
                  child: Padding(
                    padding: const EdgeInsets.all(OmiSpacing.md),
                    child: Row(
                      children: [
                        _FleetGlyph(member: m, size: 28),
                        const SizedBox(width: OmiSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(m.detail?.isNotEmpty == true ? '${m.role.label} · ${m.detail}' : m.role.label,
                                  style: OmiType.body.copyWith(fontWeight: FontWeight.w600)),
                              const SizedBox(height: 2),
                              Text(m.role.adds, style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                            ],
                          ),
                        ),
                        const SizedBox(width: OmiSpacing.sm),
                        Text(
                          m.link == FleetLink.notSetUp ? 'Set up' : fleetLinkLabel(m.link),
                          style: OmiType.footnote.copyWith(
                            color: m.isConnected ? OmiColors.success : OmiColors.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: OmiSpacing.sm),
          for (final (key, icon, label, page) in <(String, IconData, String, Widget)>[
            ('fleet_room_layout', Icons.grid_view, 'Room layout & indoor detection', const RoomLayoutPage()),
            ('fleet_context', Icons.hub, 'Digital context', const DigitalContextPage()),
            ('fleet_files', Icons.folder_open, 'Files — every device', const FilesPage()),
            ('fleet_timeline', Icons.timeline, 'Activity timeline', const ActivityTimelinePage()),
            ('fleet_wearables', Icons.sensors, 'Wearable sensors', const WearablesPage()),
          ])
            ListTile(
              key: Key(key),
              contentPadding: EdgeInsets.zero,
              leading: Icon(icon, color: OmiColors.textPrimary),
              title: Text(label, style: OmiType.body),
              trailing: Icon(Icons.chevron_right, color: OmiColors.textSecondary),
              onTap: () {
                Navigator.pop(context);
                routeToPage(context, page);
              },
            ),
          const SizedBox(height: OmiSpacing.md),
        ],
      ),
    );
  }
}

/// Per-device setup card (brand/tutorials) shown before first setup.
class _TutorialScreen extends StatelessWidget {
  const _TutorialScreen({required this.member, required this.onContinue});

  final FleetMember member;
  final void Function(BuildContext) onContinue;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Set up ${member.role.label}')),
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(OmiSpacing.md),
              child: ClipRRect(
                borderRadius: OmiRadius.lgAll,
                child: Image.asset('assets/images/tutorial-${member.role.name}.jpg', fit: BoxFit.contain),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(OmiSpacing.md, 0, OmiSpacing.md, OmiSpacing.md),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: Key('tutorial_continue_${member.role.name}'),
                onPressed: () => onContinue(context),
                child: const Text('Continue'),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _RoomScreen extends StatelessWidget {
  const _RoomScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Room1')),
      body: const RoomPage(),
    );
  }
}
