/// Room1 device screen — the "device page" opened from the fleet pill.
///
/// - Live 6-zone signal grid (near/far x left/middle/right): each cell shows
///   the radar SNR for that direction and whether it reads occupied.
/// - Easy occupied-threshold setting: a slider per zone (persisted on the
///   node via PUT /api/v1/task-models/thresholds).
/// - Running-model selection per task (presence / zone / activity).
library;

import 'dart:async';
import 'dart:math' as math;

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
    final presence = _sensing['presence'];
    final zone = _sensing['zone'];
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
            child: _RadarFan(
              zones: zones,
              track: _map(_sensing['track']),
              rThM: (_sensing['r_th_m'] as num?)?.toDouble() ?? 1.5,
              maxRangeM: (_sensing['max_range_m'] as num?)?.toDouble() ?? 3.0,
              fovDeg: (_sensing['fov_deg'] as num?)?.toDouble() ?? 120.0,
              sectorEdgeDeg: (_sensing['sector_edge_deg'] as num?)?.toDouble() ?? 15.0,
            ),
          ),
          const SizedBox(height: OmiSpacing.xs),
          _trackCaption(),
          const SizedBox(height: OmiSpacing.xs),
          for (final z in _zoneOrder)
            if (_map(zones[z])['occupied'] == true)
              Text('occupied: ${_zoneLabel(z)}',
                  style: OmiType.caption.copyWith(color: OmiColors.success)),
          Text('fan is Room1\'s view — near arc is closest to it',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
        ]),
      ),
    );
  }

  Widget _trackCaption() {
    final track = _sensing['track'];
    if (track is! Map || track.isEmpty) {
      return Text('no confirmed target', style: OmiType.footnote.copyWith(color: OmiColors.textSecondary));
    }
    final rng = (track['range_m'] as num?)?.toDouble() ?? 0;
    final ang = (track['angle_deg'] as num?)?.toDouble() ?? 0;
    final side = ang < -15 ? 'left' : ang > 15 ? 'right' : 'ahead';
    final score = (track['score'] as num?)?.toDouble();
    return Text(
      'tracked ${rng.toStringAsFixed(1)} m $side (${ang.toStringAsFixed(0)}°)'
      '${score != null ? ' · confidence ${(score * 100).round()}%' : ''}',
      style: OmiType.footnote.copyWith(color: OmiColors.accent),
    );
  }

  String _zoneLabel(String zone) => zone
      .split('_')
      .map((p) => p == 'L' ? 'left' : p == 'M' ? 'mid' : p == 'R' ? 'right' : p.toLowerCase())
      .join(' ');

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

/// Top-down radar fan: the sensor's ±60° FOV as a wedge, split into the six
/// zone regions (L/M/R bearing sectors × near/far range bands). Occupied
/// zones glow; a confirmed tracker position is drawn as a dot.
class _RadarFan extends StatelessWidget {
  const _RadarFan({
    required this.zones,
    required this.track,
    required this.rThM,
    required this.maxRangeM,
    required this.fovDeg,
    required this.sectorEdgeDeg,
  });

  final Map<String, dynamic> zones;
  final Map<String, dynamic> track;
  final double rThM;
  final double maxRangeM;
  final double fovDeg;
  final double sectorEdgeDeg;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1.5,
      child: CustomPaint(
        painter: _FanPainter(
          zones: zones,
          track: track,
          rThM: rThM,
          maxRangeM: maxRangeM,
          fovDeg: fovDeg,
          sectorEdgeDeg: sectorEdgeDeg,
        ),
      ),
    );
  }
}

class _FanPainter extends CustomPainter {
  _FanPainter({
    required this.zones,
    required this.track,
    required this.rThM,
    required this.maxRangeM,
    required this.fovDeg,
    required this.sectorEdgeDeg,
  });

  final Map<String, dynamic> zones;
  final Map<String, dynamic> track;
  final double rThM;
  final double maxRangeM;
  final double fovDeg;
  final double sectorEdgeDeg;

  static const _gap = 3.0; // px gap between zone cells

  double _rad(double deg) => deg * 3.141592653589793 / 180.0;

  /// Bearing degrees (0 = straight ahead, negative = left) + metres → canvas.
  Offset _pt(Offset apex, double scale, double bearingDeg, double rM) {
    final b = _rad(bearingDeg);
    return apex + Offset(rM * scale * math.sin(b), -rM * scale * math.cos(b));
  }

  /// Annular-sector path between bearings [b0,b1] and radii [r0,r1] metres.
  Path _wedge(Offset apex, double scale, double b0, double b1, double r0, double r1) {
    final path = Path();
    const steps = 16;
    for (var i = 0; i <= steps; i++) {
      final b = b0 + (b1 - b0) * i / steps;
      final p = _pt(apex, scale, b, r1);
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    if (r0 > 0) {
      for (var i = steps; i >= 0; i--) {
        final b = b0 + (b1 - b0) * i / steps;
        path.lineTo(_pt(apex, scale, b, r0).dx, _pt(apex, scale, b, r0).dy);
      }
    }
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final half = fovDeg / 2;
    final apex = Offset(size.width / 2, size.height - 4);
    // Fit: wedge width = 2·R·sin(half) ≤ size.width, height = R ≤ size.height-4.
    final rPx = [
      (size.height - 4) / maxRangeM,
      (size.width / 2 - 8) / (maxRangeM * math.sin(_rad(half))),
    ].reduce((a, b) => a < b ? a : b);
    final fill = Paint()..style = PaintingStyle.fill;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    // Outer wedge backdrop.
    canvas.drawPath(
      _wedge(apex, rPx, -half, half, 0, maxRangeM),
      fill..color = OmiColors.surface1,
    );

    // Zone cells: L/M/R sectors × NEAR/FAR bands, with a small angular/radial
    // gap so cells read as tiles like the old grid.
    final gapsDeg = _gap / (rPx * maxRangeM) * 57.2958;
    const sectorEdges = {'L': (-60.0, -15.0), 'M': (-15.0, 15.0), 'R': (15.0, 60.0)};
    for (final e in sectorEdges.entries) {
      final s = e.key;
      final (b0, b1) = (
        (e.value.$1).clamp(-half, half) + gapsDeg,
        (e.value.$2).clamp(-half, half) - gapsDeg,
      );
      for (final band in const ['NEAR', 'FAR']) {
        final r0 = band == 'NEAR' ? 0.0 : rThM;
        final r1 = band == 'NEAR' ? rThM : maxRangeM;
        if (r1 - r0 <= 0.02) continue;
        final z = zones['${s}_$band'];
        final occupied = z is Map && z['occupied'] == true;
        final path = _wedge(
          apex, rPx, b0, b1,
          r0 + (r0 == 0 ? 0 : _gap / rPx),
          r1 - _gap / rPx,
        );
        canvas.drawPath(
          path,
          fill..color = occupied
              ? OmiColors.success.withValues(alpha: 0.30)
              : OmiColors.surface2,
        );
        canvas.drawPath(
          path,
          stroke..color = occupied ? OmiColors.success : OmiColors.border,
        );
        // Zone label at cell centroid.
        final mid = _pt(apex, rPx, (b0 + b1) / 2, (r0 + r1) / 2);
        final tp = TextPainter(
          text: TextSpan(
            text: band == 'NEAR' ? '$s·near' : '$s·far',
            style: TextStyle(
              fontSize: 9,
              color: occupied ? OmiColors.success : OmiColors.textSecondary,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, mid - Offset(tp.width / 2, tp.height / 2));
      }
    }

    // Near/far boundary arc emphasis.
    canvas.drawPath(
      _wedge(apex, rPx, -half, half, rThM - 0.01, rThM + 0.01),
      fill..color = OmiColors.textSecondary.withValues(alpha: 0.5),
    );

    // Sensor marker at the apex.
    canvas.drawCircle(apex, 4, fill..color = OmiColors.accent);

    // Tracked target: dot + confidence ring.
    final fwd = (track['x_m'] as num?)?.toDouble();
    final lat = (track['y_m'] as num?)?.toDouble();
    if (fwd != null && lat != null) {
      final range = (track['range_m'] as num?)?.toDouble() ??
          math.sqrt(fwd * fwd + lat * lat);
      final bearing = (track['angle_deg'] as num?)?.toDouble() ??
          math.atan2(lat, fwd) * 57.2958;
      final p = _pt(apex, rPx, bearing.clamp(-half, half), range.clamp(0.05, maxRangeM));
      canvas.drawCircle(p, 10, fill..color = OmiColors.accent.withValues(alpha: 0.25));
      canvas.drawCircle(p, 5, fill..color = OmiColors.accent);
      canvas.drawCircle(p, 5, stroke..color = OmiColors.surface1);
    }
  }

  @override
  bool shouldRepaint(_FanPainter old) =>
      old.zones != zones || old.track != track || old.rThM != rThM;
}
