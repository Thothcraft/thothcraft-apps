/// Room layout + indoor detection for Room1.
///
/// The radar sees the room as 3 sectors (left/middle/right) × 2 bands
/// (near/far). Here the user names each zone ("Desk", "Bed"...), sets the
/// room size, picks the presence model (incl. the frozen radar RF), and
/// watches live presence/zone. Saved as the node's `room/v1` document so
/// zone predictions carry the user's names everywhere (timeline, Brain).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/thoth/pages/calibration_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

const _zoneIds = ['L_FAR', 'M_FAR', 'R_FAR', 'L_NEAR', 'M_NEAR', 'R_NEAR'];

String zoneDefaultName(String id) {
  final side = {'L': 'Left', 'M': 'Middle', 'R': 'Right'}[id[0]]!;
  return '$side ${id.endsWith('NEAR') ? 'near' : 'far'}';
}

class RoomLayoutPage extends StatefulWidget {
  const RoomLayoutPage({super.key});

  @override
  State<RoomLayoutPage> createState() => _RoomLayoutPageState();
}

class _RoomLayoutPageState extends State<RoomLayoutPage> {
  final _name = TextEditingController(text: 'Room1');
  final _w = TextEditingController(text: '6.0');
  final _d = TextEditingController(text: '4.0');
  final Map<String, TextEditingController> _zones = {
    for (final id in _zoneIds) id: TextEditingController(),
  };
  Map<String, dynamic> _doc = const {};
  Map<String, dynamic>? _sensing;
  String _wall = 'front';
  bool _loading = true;
  bool _saving = false;
  String? _message;
  Timer? _live;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final room = context.read<RoomProvider>();
    try {
      final doc = await room.client.room();
      _doc = doc;
      _name.text = '${doc['name'] ?? ''}'.isEmpty ? 'Room1' : '${doc['name']}';
      final dims = doc['dims'];
      if (dims is Map) {
        _w.text = '${dims['w'] ?? 6.0}';
        _d.text = '${dims['d'] ?? 4.0}';
      }
      for (final z in (doc['zones'] as List? ?? const [])) {
        if (z is Map && _zones.containsKey(z['id'])) _zones[z['id']]!.text = '${z['name'] ?? ''}';
      }
      final devs = doc['devices'];
      if (devs is List && devs.isNotEmpty && devs.first is Map) {
        _wall = _wallFromRot((devs.first['rot_y'] as num?)?.toDouble() ?? 0);
      }
    } catch (e) {
      _message = 'Could not reach Room1: $e';
    }
    if (!mounted) return;
    setState(() => _loading = false);
    unawaited(_tick(room));
    _live = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(_tick(room)));
  }

  Future<void> _tick(RoomProvider room) async {
    await room.refresh();
    try {
      final s = await room.client.sensing();
      if (mounted) setState(() => _sensing = s);
    } catch (_) {}
  }

  /// Radar boresight yaw per wall (room coords: front wall faces the
  /// room's interior = 0°; clockwise from above).
  static const _wallRot = {'front': 0.0, 'right': 90.0, 'back': 180.0, 'left': 270.0};
  static String _wallFromRot(double rot) =>
      _wallRot.entries.fold('front', (best, e) => (e.value - rot).abs() < (_wallRot[best]! - rot).abs() ? e.key : best);

  @override
  void dispose() {
    _live?.cancel();
    for (final c in [_name, _w, _d, ..._zones.values]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Zone rects in room-plan metres: Room1 sits centred on the front wall
  /// (z = 0), NEAR is the half of the room closest to it.
  List<Map<String, dynamic>> _zoneDocs(double w, double d) => [
        for (final id in _zoneIds)
          {
            'id': id,
            'name': _zones[id]!.text.trim().isEmpty ? zoneDefaultName(id) : _zones[id]!.text.trim(),
            'rect': [
              (('LMR'.indexOf(id[0])) + 0.5) * w / 3 - w / 2,
              id.endsWith('NEAR') ? d / 4 : 3 * d / 4,
              w / 3,
              d / 2,
            ],
          },
      ];

  Future<void> _save() async {
    final w = double.tryParse(_w.text) ?? 6.0;
    final d = double.tryParse(_d.text) ?? 4.0;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      final doc = Map<String, dynamic>.from(_doc)
        ..['name'] = _name.text.trim()
        ..['dims'] = {'w': w, 'd': d, 'h': (_doc['dims'] is Map ? _doc['dims']['h'] : null) ?? 2.6}
        ..['zones'] = _zoneDocs(w, d)
        // Room1 sits centred on the chosen wall at ~1.5m height, radar
        // looking into the room (boresight yaw = wallRot).
        ..['devices'] = [
          {
            'device_id': 'room1',
            'mount': 'wall',
            'pos': [0.0, 0.0, 1.5],
            'rot_y': _wallRot[_wall] ?? 0.0,
            'sensors': [
              {'type': 'radar', 'pos': [0.0, 0.0, 1.5], 'rot_y': _wallRot[_wall] ?? 0.0, 'fov_deg': 120.0, 'range_m': d},
            ],
          }
        ];
      _doc = await context.read<RoomProvider>().client.putRoom(doc);
      _message = 'Layout saved to Room1';
    } catch (e) {
      _message = 'Save failed: $e';
    }
    if (mounted) setState(() => _saving = false);
  }

  String _zoneName(String id) => _zones[id]!.text.trim().isEmpty ? zoneDefaultName(id) : _zones[id]!.text.trim();

  Future<void> _renameZone(String id) async {
    final ctl = TextEditingController(text: _zones[id]!.text);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Name the ${zoneDefaultName(id).toLowerCase()} zone'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Zone name',
            hintText: 'Desk, Bed, Door…',
          ),
          onSubmitted: (_) => Navigator.pop(ctx, true),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Set')),
        ],
      ),
    );
    if (ok == true) {
      _zones[id]!.text = ctl.text.trim();
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    final presence = room.latestFor('presence');
    final zone = room.latestFor('zone');
    final occupied = presence?['label'] == 'occupied';
    final liveZone = occupied ? '${zone?['label'] ?? ''}' : '';
    final presenceModels = room.modelsFor('presence');
    final activePresence = room.activeModelFor('presence');

    return Scaffold(
      appBar: AppBar(title: const Text('Room layout')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(OmiSpacing.md),
              children: [
                _LivePresence(presence: presence, liveZoneName: liveZone.isEmpty ? null : _zoneName(liveZone)),
                const SizedBox(height: OmiSpacing.lg),
                Text('Floor plan', style: OmiType.title3),
                const SizedBox(height: 4),
                Text('Tap a zone to name it. The lit zone is where Room1 sees someone now.',
                    style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                const SizedBox(height: OmiSpacing.sm),
                _ZoneGrid(zones: _zones, live: liveZone, nameFor: _zoneName, onTap: _renameZone),
                const SizedBox(height: OmiSpacing.xs),
                Row(children: [
                  const SizedBox(width: OmiSpacing.sm),
                  Icon(Icons.sensors, size: 14, color: OmiColors.textSecondary),
                  const SizedBox(width: 4),
                  Text('Room1 is on the', style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                  const SizedBox(width: OmiSpacing.sm),
                  for (final w in _wallRot.keys)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: ChoiceChip(
                        label: Text(w, style: OmiType.caption),
                        selected: _wall == w,
                        onSelected: (_) => setState(() => _wall = w),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  Text('wall', style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                ]),
                const SizedBox(height: OmiSpacing.sm),
                _RadarCompass(sensing: _sensing, wall: _wall),
                const SizedBox(height: OmiSpacing.lg),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text('Room details & model', style: OmiType.body.copyWith(fontWeight: FontWeight.w600)),
                  subtitle: Text('${_name.text.isEmpty ? 'Room1' : _name.text} · ${_w.text} × ${_d.text} m',
                      style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                  children: [
                    TextField(controller: _name, decoration: const InputDecoration(labelText: 'Room name')),
                    Row(children: [
                      Expanded(
                        child: TextField(
                            controller: _w,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Width (m)')),
                      ),
                      const SizedBox(width: OmiSpacing.md),
                      Expanded(
                        child: TextField(
                            controller: _d,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Depth (m)')),
                      ),
                    ]),
                    if (presenceModels.isNotEmpty) ...[
                      const SizedBox(height: OmiSpacing.md),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text('Presence model', style: OmiType.caption),
                      ),
                      const SizedBox(height: OmiSpacing.sm),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(spacing: OmiSpacing.sm, children: [
                          for (final m in presenceModels)
                            ChoiceChip(
                              label: Text(_modelLabel(m)),
                              selected: m == activePresence,
                              onSelected: (_) => room.setModel('presence', m),
                            ),
                        ]),
                      ),
                    ],
                    const SizedBox(height: OmiSpacing.md),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.tune),
                        label: const Text('Calibrate zones'),
                        onPressed: () => routeToPage(context, const CalibrationPage()),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmiSpacing.lg),
                FilledButton(
                  key: const Key('room_layout_save'),
                  onPressed: _saving ? null : _save,
                  child: Text(_saving ? 'Saving…' : 'Save layout'),
                ),
                if (_message != null) ...[
                  const SizedBox(height: OmiSpacing.md),
                  Text(_message!, style: OmiType.footnote),
                ],
              ],
            ),
    );
  }
}

String _modelLabel(String id) => switch (id) {
      'presence-snr@1' => 'Radar SNR (light)',
      'presence-occ-hier@2' => 'Radar + Wi-Fi fusion',
      'presence-rf-radar@3' => 'Radar RF (trained, 99%)',
      _ => id,
    };

class _LivePresence extends StatelessWidget {
  const _LivePresence({required this.presence, required this.liveZoneName});

  final Map<String, dynamic>? presence;
  final String? liveZoneName;

  @override
  Widget build(BuildContext context) {
    final label = '${presence?['label'] ?? 'unknown'}';
    final conf = presence?['confidence'];
    final occupied = label == 'occupied';
    return Container(
      padding: const EdgeInsets.all(OmiSpacing.md),
      decoration: BoxDecoration(color: OmiColors.surface1, borderRadius: OmiRadius.lgAll),
      child: Row(children: [
        Icon(occupied ? Icons.person : Icons.person_outline,
            color: occupied ? OmiColors.success : OmiColors.textSecondary, size: 32),
        const SizedBox(width: OmiSpacing.md),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              occupied ? 'Someone is here${liveZoneName != null ? ' · $liveZoneName' : ''}' : 'Room is $label',
              style: OmiType.body.copyWith(fontWeight: FontWeight.w600),
            ),
            if (conf is num)
              Text('${(conf * 100).round()}% · ${_modelLabel('${presence?['model'] ?? ''}')}',
                  style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
          ]),
        ),
      ]),
    );
  }
}

/// Floor-plan grid: FAR row on top (away from Room1), NEAR row below,
/// Room1 marker on the front wall. Tap a cell to rename; the live zone
/// glows.
class _ZoneGrid extends StatelessWidget {
  const _ZoneGrid({required this.zones, required this.live, required this.nameFor, required this.onTap});

  final Map<String, TextEditingController> zones;
  final String live;
  final String Function(String id) nameFor;
  final void Function(String id) onTap;

  @override
  Widget build(BuildContext context) {
    Widget cell(String id) {
      final on = id == live;
      final side = {'L': 'left', 'M': 'middle', 'R': 'right'}[id[0]]!;
      final band = id.endsWith('NEAR') ? 'near' : 'far';
      return Expanded(
        child: GestureDetector(
          onTap: () => onTap(id),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            margin: const EdgeInsets.all(3),
            padding: const EdgeInsets.symmetric(vertical: OmiSpacing.md, horizontal: 4),
            height: 76,
            decoration: BoxDecoration(
              color: on ? OmiColors.success.withValues(alpha: 0.25) : OmiColors.surface1,
              borderRadius: OmiRadius.mdAll,
              border: Border.all(color: on ? OmiColors.success : OmiColors.border, width: on ? 2 : 1),
            ),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              if (on) Icon(Icons.person, size: 16, color: OmiColors.success),
              Text(
                nameFor(id),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: OmiType.footnote.copyWith(fontWeight: FontWeight.w600),
              ),
              Text('$side · $band',
                  style: OmiType.footnote.copyWith(color: OmiColors.textSecondary, fontSize: 10)),
            ]),
          ),
        ),
      );
    }

    return Column(children: [
      Row(children: [for (final id in _zoneIds.take(3)) cell(id)]),
      Row(children: [for (final id in _zoneIds.skip(3)) cell(id)]),
    ]);
  }
}

/// Compass view from Room1's wall: three radar sectors (L/M/R) as a
/// fan — each slice fills by live SNR relative to its threshold, the
/// occupied direction lights up, values labelled in dB.
class _RadarCompass extends StatelessWidget {
  const _RadarCompass({required this.sensing, required this.wall});

  final Map<String, dynamic>? sensing;
  final String wall;

  /// Compass bearing of each wall's inward normal (0°=right/E, cw).
  static const _wallDeg = {'front': 90.0, 'right': 0.0, 'back': 270.0, 'left': 180.0};

  @override
  Widget build(BuildContext context) {
    final sectors = sensing?['sectors'];
    final rows = <Widget>[];
    for (final s in ['L', 'M', 'R']) {
      final sec = sectors is Map ? sectors[s] as Map? : null;
      final snr = (sec?['snr_db'] as num?)?.toDouble();
      final thr = (sec?['threshold_db'] as num?)?.toDouble();
      final range = (sec?['range_m'] as num?)?.toDouble();
      final occ = sec?['occupied'] == true;
      final frac = (snr != null && thr != null && thr > 0) ? (snr / thr).clamp(0.0, 1.0) : 0.0;
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(width: 18, child: Text(s, style: OmiType.caption.copyWith(fontWeight: FontWeight.w700))),
          Expanded(
            child: ClipRRect(
              borderRadius: OmiRadius.smAll,
              child: LinearProgressIndicator(
                value: frac,
                minHeight: 8,
                backgroundColor: OmiColors.surface2,
                valueColor: AlwaysStoppedAnimation(occ ? OmiColors.success : OmiColors.accent),
              ),
            ),
          ),
          const SizedBox(width: OmiSpacing.sm),
          SizedBox(
            width: 92,
            child: Text(
              snr == null ? '—' : '${snr.toStringAsFixed(1)} dB${range != null ? ' · ${range.toStringAsFixed(1)} m' : ''}',
              style: OmiType.footnote.copyWith(color: occ ? OmiColors.success : OmiColors.textSecondary),
            ),
          ),
        ]),
      ));
    }
    final bearing = (_wallDeg[wall] ?? 90).round();
    return Container(
      padding: const EdgeInsets.all(OmiSpacing.md),
      decoration: BoxDecoration(color: OmiColors.surface1, borderRadius: OmiRadius.lgAll),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.explore, size: 16, color: OmiColors.textSecondary),
          const SizedBox(width: 6),
          Text('Radar view', style: OmiType.body.copyWith(fontWeight: FontWeight.w600)),
          const Spacer(),
          Text('aims $bearing°', style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
        ]),
        const SizedBox(height: OmiSpacing.sm),
        ...rows,
        const SizedBox(height: 4),
        Text('Live signal per direction — a bar crossing the line means someone is there.',
            style: OmiType.footnote.copyWith(color: OmiColors.textSecondary, fontSize: 10)),
      ]),
    );
  }
}
