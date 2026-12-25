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

String roomZoneName(String id) {
  final parts = id.split('_');
  if (parts.length != 2) return 'Location uncertain';
  const sides = {'L':'Left','R':'Right','M':'Middle','LM':'Left–middle','MR':'Middle–right','ANY':'Sector uncertain'};
  return "${sides[parts.first] ?? 'Location uncertain'} · ${parts.last.toLowerCase()}";
}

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
  // Mount position: metres along the wall from its centre (sign follows the
  // room's +x for front/back walls, +y for side walls) and metres up.
  double _along = 0.0;
  double _height = 1.5;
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
        final dev = devs.first as Map;
        _wall = _wallFromRot((dev['rot_y'] as num?)?.toDouble() ?? 0);
        final pos = dev['pos'];
        if (pos is List && pos.length >= 3) {
          final px = (pos[0] as num?)?.toDouble() ?? 0;
          final py = (pos[1] as num?)?.toDouble() ?? 0;
          _height = ((pos[2] as num?)?.toDouble() ?? 1.5).clamp(0.3, 2.5);
          _along = (_wall == 'left' || _wall == 'right')
              ? py - (double.tryParse(_d.text) ?? 4.0) / 2
              : px;
        }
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
    final w = double.tryParse(_w.text);
    final d = double.tryParse(_d.text);
    if (w == null || d == null || !w.isFinite || !d.isFinite || w <= 0 || d <= 0) {
      setState(() => _message = 'Enter a positive width and depth in metres.');
      return;
    }
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      // Room coords: front wall is y = 0, room spans x ∈ [-w/2, w/2],
      // y ∈ [0, d]. The marker's along-wall offset becomes the in-wall
      // coordinate; height is z. Radar looks into the room (rot_y = wall yaw).
      final pos = switch (_wall) {
        'back' => [_along, d, _height],
        'left' => [-w / 2, d / 2 + _along, _height],
        'right' => [w / 2, d / 2 + _along, _height],
        _ => [_along, 0.0, _height],
      };
      final doc = Map<String, dynamic>.from(_doc)
        ..['name'] = _name.text.trim()
        ..['dims'] = {'w': w, 'd': d, 'h': (_doc['dims'] is Map ? _doc['dims']['h'] : null) ?? 2.6}
        ..['zones'] = _zoneDocs(w, d)
        ..['devices'] = [
          {
            'device_id': 'room1',
            'mount': 'wall',
            'pos': pos,
            'rot_y': _wallRot[_wall] ?? 0.0,
            'sensors': [
              {'type': 'radar', 'pos': pos, 'rot_y': _wallRot[_wall] ?? 0.0, 'fov_deg': 120.0, 'range_m': d},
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

  String _zoneName(String id) => !_zones.containsKey(id) ? roomZoneName(id)
      : _zones[id]!.text.trim().isEmpty ? zoneDefaultName(id) : _zones[id]!.text.trim();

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
                Text('Tap a zone to name it. Drag the Room1 marker to set where it sits — '
                    'the lit zone is where Room1 sees someone now.',
                    style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                const SizedBox(height: OmiSpacing.sm),
                _RoomPlan(
                  widthM: double.tryParse(_w.text) ?? 6.0,
                  depthM: double.tryParse(_d.text) ?? 4.0,
                  zones: _zones,
                  live: liveZone,
                  nameFor: _zoneName,
                  onZoneTap: _renameZone,
                  wall: _wall,
                  along: _along,
                  onDrag: (wall, along) => setState(() {
                    _wall = wall;
                    _along = along;
                  }),
                ),
                const SizedBox(height: OmiSpacing.xs),
                Row(children: [
                  Icon(Icons.sensors, size: 14, color: OmiColors.textSecondary),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      () {
                        if (_along == 0) return 'On the $_wall wall, centred';
                        final dir = (_wall == 'left' || _wall == 'right')
                            ? (_along > 0 ? 'toward the back wall' : 'toward the front wall')
                            : (_along > 0 ? 'right' : 'left');
                        return 'On the $_wall wall, ${_along.abs().toStringAsFixed(1)} m $dir of centre';
                      }(),
                      style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
                    ),
                  ),
                ]),
                Row(children: [
                  Text('Height', style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                  Expanded(
                    child: Slider(
                      value: _height,
                      min: 0.3,
                      max: 2.5,
                      divisions: 22,
                      label: '${_height.toStringAsFixed(1)} m',
                      onChanged: (v) => setState(() => _height = v),
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text('${_height.toStringAsFixed(1)} m',
                        style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                  ),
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

/// Interactive floor plan: the room outline with its 3×2 zones (FAR on
/// top, NEAR at the front wall) and a draggable Room1 marker that snaps
/// to the nearest wall. Tap a cell to rename; the live zone glows.
class _RoomPlan extends StatelessWidget {
  const _RoomPlan({
    required this.widthM,
    required this.depthM,
    required this.zones,
    required this.live,
    required this.nameFor,
    required this.onZoneTap,
    required this.wall,
    required this.along,
    required this.onDrag,
  });

  final double widthM;
  final double depthM;
  final Map<String, TextEditingController> zones;
  final String live;
  final String Function(String id) nameFor;
  final void Function(String id) onZoneTap;
  final String wall;
  final double along;
  final void Function(String wall, double along) onDrag;

  static const _marker = 30.0;

  /// The marker's in-wall coordinate for a wall ('front'/'back' run along
  /// room x, sides along room y). Returned so a drag can clamp the offset.
  double _alongLimit(String w) => (w == 'left' || w == 'right' ? depthM : widthM) / 2 - 0.25;

  void _handleDrag(Offset local, Size size) {
    // Distance to each wall edge decides which wall the marker snaps to.
    final dTop = local.dy;
    final dBottom = size.height - local.dy;
    final dLeft = local.dx;
    final dRight = size.width - local.dx;
    final min = [dBottom, dTop, dLeft, dRight].reduce((a, b) => a < b ? a : b);
    final w = min == dBottom ? 'front' : min == dTop ? 'back' : min == dLeft ? 'left' : 'right';
    final sx = size.width / widthM;
    final sy = size.height / depthM;
    final along = (w == 'front' || w == 'back')
        ? (local.dx - size.width / 2) / sx
        : (local.dy - size.height / 2) / sy;
    final limit = _alongLimit(w);
    onDrag(w, along.clamp(-limit, limit));
  }

  @override
  Widget build(BuildContext context) {
    final aspect = (widthM / depthM).clamp(0.6, 1.8);
    return AspectRatio(
      aspectRatio: aspect,
      child: LayoutBuilder(builder: (context, c) {
        final size = Size(c.maxWidth, c.maxWidth / aspect);
        final sx = size.width / widthM;
        final sy = size.height / depthM;
        // Marker centre in px for the current wall + offset.
        final Offset centre = switch (wall) {
          'back' => Offset(size.width / 2 + along * sx, 0),
          'left' => Offset(0, size.height / 2 + along * sy),
          'right' => Offset(size.width, size.height / 2 + along * sy),
          _ => Offset(size.width / 2 + along * sx, size.height),
        };
        Widget cell(String id) {
          final on = id == live;
          final side = {'L': 'left', 'M': 'middle', 'R': 'right'}[id[0]]!;
          final band = id.endsWith('NEAR') ? 'near' : 'far';
          return Expanded(
            child: GestureDetector(
              onTap: () => onZoneTap(id),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                margin: const EdgeInsets.all(3),
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                decoration: BoxDecoration(
                  color: on ? OmiColors.success.withValues(alpha: 0.25) : OmiColors.surface1,
                  borderRadius: OmiRadius.mdAll,
                  border: Border.all(color: on ? OmiColors.success : OmiColors.border, width: on ? 2 : 1),
                ),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (on) Icon(Icons.person, size: 14, color: OmiColors.success),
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

        return GestureDetector(
          onPanDown: (d) => _handleDrag(d.localPosition, size),
          onPanUpdate: (d) => _handleDrag(d.localPosition, size),
          child: Container(
            decoration: BoxDecoration(
              color: OmiColors.surface2.withValues(alpha: 0.3),
              border: Border.all(color: OmiColors.border, width: 2),
              borderRadius: OmiRadius.mdAll,
            ),
            child: Stack(clipBehavior: Clip.none, children: [
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Column(children: [
                    Expanded(child: Row(children: [for (final id in _zoneIds.take(3)) cell(id)])),
                    Expanded(child: Row(children: [for (final id in _zoneIds.skip(3)) cell(id)])),
                  ]),
                ),
              ),
              Positioned(
                left: centre.dx - _marker / 2,
                top: centre.dy - _marker / 2,
                width: _marker,
                height: _marker,
                child: IgnorePointer(
                  child: Container(
                    decoration: BoxDecoration(
                      color: OmiColors.accent,
                      shape: BoxShape.circle,
                      border: Border.all(color: OmiColors.surface0, width: 2),
                      boxShadow: [BoxShadow(color: OmiColors.accent.withValues(alpha: 0.4), blurRadius: 8)],
                    ),
                    child: Icon(Icons.sensors, size: 16, color: OmiColors.onAccent),
                  ),
                ),
              ),
            ]),
          ),
        );
      }),
    );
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
