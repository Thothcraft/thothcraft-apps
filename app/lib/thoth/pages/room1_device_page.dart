/// Room1 device screen — the "device page" opened from the fleet pill.
///
/// - Live 6-zone signal grid (near/far x left/middle/right): each cell shows
///   the radar SNR for that direction and whether it reads occupied.
/// - Easy occupied-threshold setting: a slider per zone (persisted on the
///   node via PUT /api/v1/task-models/thresholds).
/// - Running-model selection per task (presence / zone / activity).
library;
import 'desk_map.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/thoth/pages/calibration_page.dart';
import 'package:omi/thoth/pages/integrations_card.dart';
import 'package:omi/thoth/pages/room_layout_page.dart';
import 'package:omi/thoth/pages/tasks_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

class Room1DevicePage extends StatefulWidget {
  const Room1DevicePage({super.key});

  @override
  State<Room1DevicePage> createState() => _Room1DevicePageState();
}

class _Room1DevicePageState extends State<Room1DevicePage> {
  static const _zoneOrder = ['L_NEAR', 'M_NEAR', 'R_NEAR', 'L_FAR', 'M_FAR', 'R_FAR'];

  Timer? _poll;
  bool _refreshing = false;
  Map<String, dynamic> _sensing = const {};
  DateTime? _lastOk;
  String? _error;
  RoomProvider? _room;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _room = context.read<RoomProvider>();
      _refresh();
      _poll = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
      _room?.startPolling();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _room?.stopPolling();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (!mounted || _refreshing) return;
    _refreshing = true;
    try {
      final s = await context.read<RoomProvider>().client.sensing();
      if (mounted) setState(() {
        _sensing = s;
        _lastOk = DateTime.now();
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      _refreshing = false;
    }
  }

  Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : const {};

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    if (!room.isConfigured) return const Scaffold(body: Center(child: Text('Set up Room1 first')));
    final zones = _map(_sensing['zones']);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Room1'),
        actions: [
          IconButton(
            icon: const Icon(Icons.wifi),
            tooltip: 'Change Wi-Fi',
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Change Wi-Fi?'),
                  content: const Text(
                      'Room1 will drop its current Wi-Fi network and you can provision a new one.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Change')),
                  ],
                ),
              );
              if (ok == true) {
                await room.changeWifi();
                if (context.mounted) Navigator.pop(context);
              }
            },
          ),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.md),
        children: [
          _statusHeader(room),
          DeskMap(room),
          const SizedBox(height: OmiSpacing.md),
          _zoneGrid(zones),
          const SizedBox(height: OmiSpacing.md),
          _thresholdCard(zones),
          const SizedBox(height: OmiSpacing.md),
          _modelsCard(room),
          const SizedBox(height: OmiSpacing.md),
          const IntegrationsCard(),
          const SizedBox(height: OmiSpacing.md),
          _linksCard(),
          if (_error != null) ...[
            const SizedBox(height: OmiSpacing.sm),
            Text(_error!, style: OmiType.caption.copyWith(color: OmiColors.danger)),
          ],
        ],
      ),
    );
  }

  Widget _statusHeader(RoomProvider room) {
    final live = _lastOk != null &&
        DateTime.now().difference(_lastOk!).inSeconds <= 15 &&
        ((_sensing['frames'] as num?)?.toInt() ?? 0) > 0;
    final presence = live ? _sensing['presence'] : null;
    final zone = live ? _sensing['zone'] : null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Row(children: [
          Icon(Icons.circle, size: 10, color: room.connected ? OmiColors.success : OmiColors.danger),
          const SizedBox(width: OmiSpacing.sm),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                room.usingRelay ? 'via Brain relay' : room.baseUrl,
                style: OmiType.title3,
              ),
              Text(
                'presence: ${presence ?? '—'}   zone: ${zone ?? '—'}   near/far: ${_sensing['r_th_m'] ?? '—'} m',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _zoneGrid(Map<String, dynamic> zones) {
    final frames = (_sensing['frames'] as num?)?.toInt() ?? 0;
    final ageS = _lastOk == null ? -1 : DateTime.now().difference(_lastOk!).inSeconds;
    final stale = ageS < 0 || ageS > 15;
    final live = !stale && frames > 0;
    final freshness = live
        ? 'live · $frames frames'
        : frames == 0 && !stale
            ? 'radar feed stalled'
            : ageS < 0
                ? 'waiting for first reading'
                : 'stale — last update ${ageS}s ago';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Where the room reads activity', style: OmiType.title3)),
            Icon(Icons.circle,
                size: 8, color: live ? OmiColors.success : OmiColors.danger),
            const SizedBox(width: OmiSpacing.xs),
            Text(freshness,
                style: OmiType.caption.copyWith(
                    color: live ? OmiColors.textSecondary : OmiColors.danger)),
          ]),
          const SizedBox(height: OmiSpacing.sm),
          Opacity(
            opacity: stale ? 0.35 : 1.0,
            child: GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 1.5,
            children: [
              for (final z in _zoneOrder) _zoneCell(z, live ? _map(zones[z]) : const {}),
            ],
            ),
          ),
          const SizedBox(height: OmiSpacing.xs),
          Text('near row — the side closest to Room1', style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
        ]),
      ),
    );
  }

  Widget _zoneCell(String zone, Map<String, dynamic> z) {
    final occupied = z['occupied'] == true;
    final snr = (z['snr_db'] as num?)?.toDouble();
    final th = (z['threshold_db'] as num?)?.toDouble();
    final margin = snr == null || th == null ? null : snr - th;
    final frac = snr == null || th == null || th <= 0 ? null : (snr / (th * 2)).clamp(0.0, 1.0).toDouble();
    final label = zone
        .split('_')
        .map((p) => p == 'L' ? 'left' : p == 'M' ? 'mid' : p == 'R' ? 'right' : p.toLowerCase())
        .join(' ');
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: const EdgeInsets.all(OmiSpacing.sm),
      decoration: BoxDecoration(
        color: occupied ? OmiColors.success.withValues(alpha: 0.25) : OmiColors.surface2,
        borderRadius: OmiRadius.mdAll,
        border: Border.all(color: occupied ? OmiColors.success : OmiColors.surface3),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: OmiType.caption),
        const Spacer(),
        Text(snr == null ? '—' : '${snr.toStringAsFixed(1)} dB',
            style: OmiType.body.copyWith(fontWeight: FontWeight.w700)),
        if (margin != null)
          Text('${margin >= 0 ? '+' : ''}${margin.toStringAsFixed(1)} dB vs threshold', style: OmiType.footnote),
        const SizedBox(height: 4),
        if (frac != null) ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: frac,
            minHeight: 4,
            backgroundColor: OmiColors.surface3,
            color: occupied ? OmiColors.success : OmiColors.accent,
          ),
        ),
      ]),
    );
  }

  Widget _thresholdCard(Map<String, dynamic> zones) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Occupied threshold per section', style: OmiType.title3),
          Text('Drag to make a section more or less sensitive (dB above the empty-room baseline).',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
          const SizedBox(height: OmiSpacing.sm),
          for (final z in _zoneOrder) _thresholdRow(z, _map(zones[z])),
          const SizedBox(height: OmiSpacing.xs),
          Row(children: [
            const Icon(Icons.place_outlined, size: 16),
            const SizedBox(width: OmiSpacing.xs),
            Expanded(child: Text('near / far boundary: ${(_sensing['r_th_m'] as num?)?.toStringAsFixed(2) ?? '—'} m',
                style: OmiType.caption)),
            TextButton(
              onPressed: () => _setRangeThreshold(),
              child: const Text('Adjust'),
            ),
          ]),
        ]),
      ),
    );
  }

  Widget _thresholdRow(String zone, Map<String, dynamic> z) {
    final th = (z['threshold_db'] as num?)?.toDouble() ?? 6.0;
    final label = zone
        .split('_')
        .map((p) => p == 'L' ? 'left' : p == 'M' ? 'mid' : p == 'R' ? 'right' : p.toLowerCase())
        .join(' ');
    return Row(children: [
      SizedBox(width: 92, child: Text(label, style: OmiType.caption)),
      Expanded(
        child: Slider(
          value: th.clamp(1.0, 20.0),
          min: 1,
          max: 20,
          divisions: 38,
          label: th.toStringAsFixed(1) + ' dB',
          onChangeEnd: (v) => _setZoneThreshold(zone, v),
          onChanged: (v) {
            final zs = _sensing['zones'];
            if (zs is Map && zs[zone] is Map) {
              setState(() => (zs[zone] as Map)['threshold_db'] = v);
            }
          },
        ),
      ),
      SizedBox(width: 44, child: Text('${th.toStringAsFixed(1)}', style: OmiType.caption)),
    ]);
  }

  Future<void> _setZoneThreshold(String zone, double v) async {
    try {
      final snap = await context.read<RoomProvider>().client.setThresholds(zones: {zone: v});
      if (mounted) setState(() => _sensing = snap);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _setRangeThreshold() async {
    final ctl = TextEditingController(text: '${_sensing['r_th_m'] ?? 1.5}');
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Near / far boundary'),
        content: TextField(
          controller: ctl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(suffixText: 'metres', labelText: 'Boundary'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, double.tryParse(ctl.text)), child: const Text('Set')),
        ],
      ),
    );
    if (v == null || !mounted) return;
    try {
      final snap = await context.read<RoomProvider>().client.setThresholds(rThM: v);
      if (mounted) setState(() => _sensing = snap);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Widget _modelsCard(RoomProvider room) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Running models', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.sm),
          for (final task in ['presence', 'zone', 'activity'])
            Row(children: [
              SizedBox(width: 80, child: Text(task, style: OmiType.caption)),
              Expanded(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: room.activeModelFor(task),
                  items: [for (final m in room.modelsFor(task)) DropdownMenuItem(value: m, child: Text(m))],
                  onChanged: (v) => v == null ? null : room.setModel(task, v),
                ),
              ),
            ]),
        ]),
      ),
    );
  }

  Widget _linksCard() {
    return Card(
      child: Column(children: [
        ListTile(
          leading: const Icon(Icons.grid_view),
          title: const Text('Room layout & indoor detection'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => routeToPage(context, const RoomLayoutPage()),
        ),
        ListTile(
          leading: const Icon(Icons.tune),
          title: const Text('Calibration wizard'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => routeToPage(context, const CalibrationPage()),
        ),
        ListTile(
          leading: const Icon(Icons.task_alt),
          title: const Text('Tasks (codex workspace)'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => routeToPage(context, const TasksPage()),
        ),
      ]),
    );
  }
}
