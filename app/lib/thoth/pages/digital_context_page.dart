/// Digital context — connected apps plus every device's live state and
/// current activity in one place.
///
/// Apps: integrations stored on Brain (`/v1/task-integrations`) —
/// connected vs. not connected. Devices: fleet link state merged with the
/// latest `/v1/activity` event per device so each row answers "online or
/// offline, and what is it doing right now" (e.g. desktop → the app in
/// the foreground, necklace → recording, watch → posture).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/thoth/buds_link.dart';
import 'package:omi/thoth/fleet.dart';
import 'package:omi/thoth/saved_ble_peers.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/thoth/watch_link.dart';
import 'package:omi/ui/ui.dart';

/// App keys we know how to render, in display order. Anything extra the
/// backend stores is appended after these.
const _knownApps = <String, (String, IconData)>{
  'google': ('Google', Icons.account_circle),
  'google_calendar': ('Google Calendar', Icons.calendar_today),
  'gmail': ('Gmail', Icons.mail),
  'apple_health': ('Apple Health', Icons.favorite),
};

/// Devices that post to /v1/activity without a fleet role — tracked by
/// event recency alone.
const _virtualDevices = <String, (String, IconData)>{
  'desktop': ('Desktop', Icons.desktop_windows),
  'phone': ('This phone', Icons.smartphone),
};

class _DeviceActivity {
  _DeviceActivity({required this.label, required this.ts, this.detail});

  final String label;
  final String? detail;
  final DateTime ts;
}

class DigitalContextPage extends StatefulWidget {
  const DigitalContextPage({super.key});

  @override
  State<DigitalContextPage> createState() => _DigitalContextPageState();
}

class _DigitalContextPageState extends State<DigitalContextPage> {
  Map<String, Map<String, dynamic>> _integrations = const {};
  Map<String, _DeviceActivity> _latest = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final room = context.read<RoomProvider>();
    unawaited(room.refreshFleet());
    final integrations = <String, Map<String, dynamic>>{};
    final latest = <String, _DeviceActivity>{};
    try {
      final resp = await makeApiCall(
          url: '${Env.apiBaseUrl}v1/task-integrations', headers: const {}, method: 'GET', body: '', signOutOn401: false);
      if (resp != null && resp.statusCode == 200) {
        final map = (jsonDecode(resp.body) as Map)['integrations'];
        if (map is Map) {
          for (final e in map.entries) {
            if (e.value is Map) integrations['${e.key}'] = Map<String, dynamic>.from(e.value as Map);
          }
        }
      }
    } catch (_) {}
    try {
      final resp = await makeApiCall(
          url: '${Env.apiBaseUrl}v1/activity?limit=300', headers: const {}, method: 'GET', body: '', signOutOn401: false);
      if (resp != null && resp.statusCode == 200) {
        final rows = (jsonDecode(resp.body) as Map)['events'] as List? ?? const [];
        for (final e in rows.whereType<Map>()) {
          final device = '${e['device'] ?? ''}';
          final ts = DateTime.tryParse('${e['ts']}');
          if (device.isEmpty || ts == null || latest.containsKey(device)) continue;
          latest[device] = _DeviceActivity(label: '${e['label']}', detail: e['detail'] as String?, ts: ts.toLocal());
        }
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _integrations = integrations;
      _latest = latest;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final device = context.watch<DeviceProvider>();
    final room = context.watch<RoomProvider>();
    final fleet = computeFleet(
      connectedDevice: device.connectedDevice,
      pairedDevice: device.pairedDevice,
      roomConfigured: room.isConfigured,
      roomConnected: room.connected,
      roomBle: room.bleDevices,
      roomBleNearby: room.discoveredRooms.isNotEmpty,
      watchSaved: SavedBlePeers.watchId.isNotEmpty,
    watchPhoneLinked: WatchImuLink.instance.connected,
      budsPhoneLinked: BudsLink.instance.connected,
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Digital context')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(OmiSpacing.md),
          children: [
            Text('Connected apps', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.sm),
            _appsCard(),
            const SizedBox(height: OmiSpacing.lg),
            Text('Devices', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.sm),
            for (final m in fleet) _deviceRow(member: m),
            for (final e in _virtualDevices.entries) _virtualRow(e.key, e.value.$1, e.value.$2),
            if (_loading)
              const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator())),
          ],
        ),
      ),
    );
  }

  Widget _appsCard() {
    final keys = <String>{
      ..._knownApps.keys,
      ..._integrations.keys,
    }.toList();
    final anyConnected = keys.any((k) => _integrations[k]?['connected'] == true);
    return Container(
      padding: const EdgeInsets.all(OmiSpacing.md),
      decoration: BoxDecoration(color: OmiColors.surface1, borderRadius: OmiRadius.lgAll),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final k in keys)
            _appRow(k),
          if (!anyConnected && !_loading)
            Padding(
              padding: const EdgeInsets.only(top: OmiSpacing.xs),
              child: Text('No apps connected yet — connect them from Settings → Integrations.',
                  style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
            ),
        ],
      ),
    );
  }

  Widget _appRow(String key) {
    final doc = _integrations[key];
    final connected = doc?['connected'] == true;
    final (name, icon) = _knownApps[key] ?? (key.replaceAll('_', ' '), Icons.extension);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        Icon(icon, size: 18, color: OmiColors.textPrimary),
        const SizedBox(width: OmiSpacing.sm),
        Expanded(child: Text(name, style: OmiType.body)),
        Text(connected ? 'Connected' : 'Not connected',
            style: OmiType.footnote.copyWith(
                color: connected ? OmiColors.success : OmiColors.textSecondary, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  Widget _deviceRow({required FleetMember member}) {
    final roleKey = switch (member.role) {
      FleetRole.room1 => 'room1',
      FleetRole.necklace => 'necklace',
      FleetRole.watch => 'watch',
      FleetRole.earbuds => 'earbuds',
    };
    return _ContextRow(
      iconAsset: member.role.iconAsset,
      title: member.detail?.isNotEmpty == true ? '${member.role.label} · ${member.detail}' : member.role.label,
      online: member.isConnected,
      stateLabel: fleetLinkLabel(member.link),
      activity: _latest[roleKey],
    );
  }

  Widget _virtualRow(String key, String name, IconData icon) {
    final act = _latest[key];
    final recent = act != null && DateTime.now().difference(act.ts) < const Duration(minutes: 15);
    return _ContextRow(
      icon: icon,
      title: name,
      online: recent,
      stateLabel: act == null ? 'No activity reported' : (recent ? 'Active' : 'Idle'),
      activity: act,
    );
  }
}

class _ContextRow extends StatelessWidget {
  const _ContextRow({
    this.iconAsset,
    this.icon,
    required this.title,
    required this.online,
    required this.stateLabel,
    this.activity,
  });

  final String? iconAsset;
  final IconData? icon;
  final String title;
  final bool online;
  final String stateLabel;
  final _DeviceActivity? activity;

  @override
  Widget build(BuildContext context) {
    final ago = activity == null ? null : _ago(activity!.ts);
    return Container(
      margin: const EdgeInsets.only(bottom: OmiSpacing.sm),
      padding: const EdgeInsets.all(OmiSpacing.md),
      decoration: BoxDecoration(color: OmiColors.surface1, borderRadius: OmiRadius.lgAll),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 8,
          height: 8,
          margin: const EdgeInsets.only(top: 6, right: OmiSpacing.sm),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: online ? OmiColors.success : OmiColors.textSecondary,
          ),
        ),
        SizedBox(
          width: 26,
          height: 26,
          child: iconAsset != null
              ? Image.asset(iconAsset!, color: OmiColors.textPrimary)
              : Icon(icon ?? Icons.devices, size: 22, color: OmiColors.textPrimary),
        ),
        const SizedBox(width: OmiSpacing.sm),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(title, style: OmiType.body.copyWith(fontWeight: FontWeight.w600))),
              Text(stateLabel,
                  style: OmiType.footnote.copyWith(
                      color: online ? OmiColors.success : OmiColors.textSecondary, fontWeight: FontWeight.w600)),
            ]),
            if (activity != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '${activity!.label}${ago != null ? ' · $ago' : ''}',
                  style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ]),
        ),
      ]),
    );
  }
}

String _ago(DateTime ts) {
  final d = DateTime.now().difference(ts);
  if (d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes}m ago';
  if (d.inHours < 24) return '${d.inHours}h ago';
  return '${d.inDays}d ago';
}
