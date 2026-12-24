/// One timeline of physical + digital activity across every device.
///
/// Physical: Room1's predictions — presence, zone (named via the room
/// layout), and posture/activity from the watch/necklace IMU (stand / sit /
/// sleep / walk). Digital: events devices post to Brain `/v1/activity`
/// (desktop app focus, phone sessions, recordings).
library;
import 'desk_map.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/thoth/fleet.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';

enum TimelineFilter { all, physical, digital, audio, wireless }

Color _kindColor(String kind) => switch (kind) {
      'physical' => OmiColors.success,
      'audio' => Colors.deepOrange,
      'wireless' => Colors.teal,
      _ => OmiColors.accent,
    };

class TimelineEvent {
  TimelineEvent({required this.ts, required this.device, required this.kind, required this.label, this.detail});

  final DateTime ts;
  final String device;
  final String kind;
  final String label;
  final String? detail;
}

/// Collapse Room1's per-tick predictions to label changes per task.
List<TimelineEvent> roomPredictionEvents(List<dynamic> predictions, Map<String, String> zoneNames) {
  final rows = predictions.whereType<Map>().toList()
    ..sort((a, b) => ((a['ts'] as num?) ?? 0).compareTo((b['ts'] as num?) ?? 0));
  final last = <String, String>{};
  final out = <TimelineEvent>[];
  for (final p in rows) {
    final task = '${p['task'] ?? ''}';
    var label = '${p['label'] ?? ''}';
    final ts = p['ts'];
    if (task.isEmpty || label.isEmpty || label.toLowerCase() == 'unknown' || ts is! num) continue;
    if (last[task] == label) continue;
    last[task] = label;
    String device = 'room1';
    switch (task) {
      case 'zone':
        if (label.toUpperCase() == 'EMPTY') continue;
        label = 'In ${zoneNames[label] ?? label}';
      case 'presence':
        label = label == 'occupied' ? 'Room occupied' : 'Room empty';
      case 'activity':
        device = '${(p['meta'] is Map ? p['meta']['source'] : null) ?? 'watch'}';
        label = switch (label) {
          'lying' => 'Sleeping / lying down',
          'sitting' => 'Sitting',
          'standing' => 'Standing',
          'walking' => 'Walking',
          _ => label,
        };
    }
    out.add(TimelineEvent(
      ts: DateTime.fromMillisecondsSinceEpoch((ts * 1000).round()),
      device: device,
      kind: 'physical',
      label: label,
      detail: p['confidence'] is num ? '${((p['confidence'] as num) * 100).round()}%' : null,
    ));
  }
  return out;
}

class ActivityTimelinePage extends StatefulWidget {
  const ActivityTimelinePage({super.key, this.preview = false});

  final bool preview;

  @override
  State<ActivityTimelinePage> createState() => _ActivityTimelinePageState();
}

class _ActivityTimelinePageState extends State<ActivityTimelinePage> {
  static const _windowOptions = <int>[3600, 10800, 21600];

  TimelineFilter _filter = TimelineFilter.all;
  List<TimelineEvent> _events = const [];
  List<dynamic> _predictions = const [];
  List<Map<String, dynamic>> _snrPoints = const [];
  double _thresholdDb = 6.0;
  int _windowS = 10800;
  bool _loading = true;
  String? _note;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    final room = context.read<RoomProvider>();
    final events = <TimelineEvent>[];
    final notes = <String>[];
    var predictions = const <dynamic>[];
    var snrPoints = const <Map<String, dynamic>>[];
    var sectorThresholds = const <String, double>{};
    if (room.isConfigured) {
      try {
        final zoneNames = <String, String>{};
        try {
          final doc = await room.client.room();
          for (final z in (doc['zones'] as List? ?? const [])) {
            if (z is Map) zoneNames['${z['id']}'] = '${z['name']}';
          }
        } catch (_) {}
        predictions = await room.client.predictions(limit: 500);
        events.addAll(roomPredictionEvents(predictions, zoneNames));
        if (!widget.preview) {
          try {
            final hist = await room.client.sensingHistory(windowS: _windowS.toDouble());
            snrPoints = (hist['points'] as List? ?? const [])
                .whereType<Map>()
                .map((p) => Map<String, dynamic>.from(p))
                .toList(growable: false);
            final th = hist['thresholds'];
            if (th is Map) {
              sectorThresholds = {
                for (final e in th.entries) '${e.key}': (e.value as num).toDouble(),
              };
            }
          } catch (_) {
            notes.add('Room signal history unavailable on this Room1 build.');
          }
        }
      } catch (_) {
        notes.add('Room1 not reachable — physical activity from it is hidden.');
      }
    } else {
      notes.add('Set up Room1 to add presence, zones and posture.');
    }
    try {
      final resp = await makeApiCall(
          url: '${Env.apiBaseUrl}v1/activity?limit=${widget.preview ? 20 : 300}',
          headers: const {},
          method: 'GET',
          body: '',
          signOutOn401: false);
      if (resp != null && resp.statusCode == 200) {
        final activity = jsonDecode(resp.body) as Map;
        final rows = activity['events'] as List? ?? const [];
        final sources = activity['sources'];
        if (sources is Map) {
          for (final source in sources.entries) {
            if (source.value != 'ok') {
              notes.add('${source.key}: ${source.value == 'not_configured' ? 'not connected' : 'unavailable'}.');
            }
          }
        }
        for (final e in rows.whereType<Map>()) {
          final ts = DateTime.tryParse('${e['ts']}');
          if (ts == null) continue;
          events.add(TimelineEvent(
            ts: ts.toLocal(),
            device: '${e['device'] ?? 'phone'}',
            kind: '${e['kind'] ?? 'digital'}',
            label: '${e['label']}',
            detail: e['detail'] as String?,
          ));
        }
      } else {
        notes.add('Local activity service unavailable.');
      }
    } catch (_) {
      notes.add('Local activity service unavailable.');
    }
    events.sort((a, b) => b.ts.compareTo(a.ts));
    if (!mounted) return;
    final unique = <String, TimelineEvent>{};
    for (final event in events) {
      unique.putIfAbsent(
          '${event.ts.millisecondsSinceEpoch}:${event.kind}:${event.device}:${event.label}', () => event);
    }
    setState(() {
      _events = unique.values.toList();
      _predictions = predictions;
      _snrPoints = snrPoints;
      if (sectorThresholds.isNotEmpty) {
        _thresholdDb = sectorThresholds.values.reduce((a, b) => a > b ? a : b);
      }
      _loading = false;
      _note = notes.isEmpty ? null : notes.join(' ');
    });
  }

  Future<void> _setWindow(int seconds) async {
    setState(() => _windowS = seconds);
    final room = context.read<RoomProvider>();
    if (!room.isConfigured) return;
    try {
      final hist = await room.client.sensingHistory(windowS: seconds.toDouble());
      if (!mounted) return;
      setState(() {
        _snrPoints = (hist['points'] as List? ?? const [])
            .whereType<Map>()
            .map((p) => Map<String, dynamic>.from(p))
            .toList(growable: false);
      });
    } catch (_) {}
  }

  Future<void> _applyThreshold(double db) async {
    final room = context.read<RoomProvider>();
    if (!room.isConfigured) return;
    try {
      await room.client.setThresholds(sectors: {'L': db, 'M': db, 'R': db});
      if (!mounted) return;
      setState(() => _thresholdDb = db);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final shown = _events.where((e) => _filter == TimelineFilter.all || e.kind == _filter.name).toList(growable: false);
    if (widget.preview) {
      return Card(
        margin: const EdgeInsets.symmetric(horizontal: OmiSpacing.md, vertical: OmiSpacing.xs),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ListTile(
            title: const Text('Activity timeline'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ActivityTimelinePage()),
            ),
          ),
          if (_loading)
            const LinearProgressIndicator()
          else if (shown.isEmpty)
            const Padding(padding: EdgeInsets.all(12), child: Text('No recent activity'))
          else
            for (final event in shown.take(4))
              Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: _EventRow(event: event)),
        ]),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Activity timeline')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(OmiSpacing.md),
          children: [
            DeskMap(context.read<RoomProvider>()),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SegmentedButton<TimelineFilter>(
                segments: const [
                  ButtonSegment(value: TimelineFilter.all, label: Text('All')),
                  ButtonSegment(value: TimelineFilter.physical, label: Text('Physical')),
                  ButtonSegment(value: TimelineFilter.digital, label: Text('Digital')),
                  ButtonSegment(value: TimelineFilter.audio, label: Text('Audio')),
                  ButtonSegment(value: TimelineFilter.wireless, label: Text('Wireless')),
                ],
                selected: {_filter},
                onSelectionChanged: (s) => setState(() => _filter = s.first),
              ),
            ),
            if (_note != null) ...[
              const SizedBox(height: OmiSpacing.sm),
              Text(_note!, style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
            ],
            const SizedBox(height: OmiSpacing.sm),
            Row(children: [
              _LegendDot(color: _kindColor('physical'), label: 'Physical — room, body'),
              const SizedBox(width: OmiSpacing.md),
              _LegendDot(color: _kindColor('digital'), label: 'Digital — apps, screens'),
            ]),
            const SizedBox(height: OmiSpacing.md),
            _graphCard(),
            const SizedBox(height: OmiSpacing.md),
            if (_loading)
              const Center(child: Padding(padding: EdgeInsets.all(32), child: CircularProgressIndicator()))
            else if (shown.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Text('Nothing yet. Wear your watch, open the desktop app, or walk into the room.',
                    textAlign: TextAlign.center, style: OmiType.body.copyWith(color: OmiColors.textSecondary)),
              )
            else
              for (var i = 0; i < shown.length; i++) ...[
                if (i == 0 || !_sameDay(shown[i - 1].ts, shown[i].ts))
                  Padding(
                    padding: const EdgeInsets.only(top: OmiSpacing.md, bottom: OmiSpacing.xs),
                    child: Text(_dayLabel(shown[i].ts), style: OmiType.title3),
                  ),
                _EventRow(event: shown[i]),
              ],
          ],
        ),
      ),
    );
  }

  Widget _graphCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Signal & activity', style: OmiType.title3)),
            for (final s in _windowOptions)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: ChoiceChip(
                  label: Text('${s ~/ 3600}h', style: OmiType.caption),
                  selected: _windowS == s,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => _setWindow(s),
                ),
              ),
          ]),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            _snrPoints.isEmpty
                ? 'Drag the dashed line to set how much signal counts as someone being there.'
                : 'Room signal vs the occupied threshold — drag the dashed line.',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.sm),
          _ActivityChart(
            windowS: _windowS,
            snrPoints: _snrPoints,
            thresholdDb: _thresholdDb,
            predictions: _predictions,
            events: _events,
            onThresholdPreview: (v) => setState(() => _thresholdDb = v),
            onThresholdCommit: _applyThreshold,
          ),
          const SizedBox(height: OmiSpacing.xs),
          Row(children: [
            _LegendDot(color: OmiColors.accent, label: 'room signal'),
            const SizedBox(width: OmiSpacing.md),
            const _LegendDot(color: Colors.redAccent, label: 'audio'),
            const SizedBox(width: OmiSpacing.md),
            _LegendDot(color: OmiColors.success, label: 'body activity'),
            const SizedBox(width: OmiSpacing.md),
            _LegendDot(color: OmiColors.accent.withValues(alpha: 0.6), label: 'digital'),
          ]),
        ]),
      ),
    );
  }
}

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

String _dayLabel(DateTime d) {
  final now = DateTime.now();
  if (_sameDay(d, now)) return 'Today';
  if (_sameDay(d, now.subtract(const Duration(days: 1)))) return 'Yesterday';
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

String _deviceIcon(String device) => switch (device) {
      'room1' => FleetRole.room1.iconAsset,
      'watch' => FleetRole.watch.iconAsset,
      'necklace' => FleetRole.necklace.iconAsset,
      'earbuds' => FleetRole.earbuds.iconAsset,
      _ => '',
    };

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
      const SizedBox(width: 6),
      Text(label, style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
    ]);
  }
}

/// Interactive time graph: room SNR vs a draggable occupied threshold on top,
/// audio / wearable / digital activity lanes below — one shared time axis.
class _ActivityChart extends StatefulWidget {
  const _ActivityChart({
    required this.windowS,
    required this.snrPoints,
    required this.thresholdDb,
    required this.predictions,
    required this.events,
    required this.onThresholdPreview,
    required this.onThresholdCommit,
  });

  final int windowS;
  final List<Map<String, dynamic>> snrPoints;
  final double thresholdDb;
  final List<dynamic> predictions;
  final List<TimelineEvent> events;
  final ValueChanged<double> onThresholdPreview;
  final ValueChanged<double> onThresholdCommit;

  static const chartH = 150.0;
  static const laneH = 20.0;
  static const axisH = 22.0;

  double get _yMax {
    var m = 12.0;
    for (final p in snrPoints) {
      for (final d in const ['L', 'M', 'R']) {
        final v = (p[d] as num?)?.toDouble() ?? 0;
        if (v > m) m = v;
      }
    }
    if (thresholdDb * 1.6 > m) m = thresholdDb * 1.6;
    return m * 1.1;
  }

  @override
  State<_ActivityChart> createState() => _ActivityChartState();
}

class _ActivityChartState extends State<_ActivityChart> {
  bool _dragging = false;

  double get _t1 {
    final last = widget.snrPoints.isEmpty ? null : (widget.snrPoints.last['ts'] as num?)?.toDouble();
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    return last != null && last > now - 60 ? now : (last ?? now);
  }

  double _yToDb(double y) {
    final v = (1 - (y / _ActivityChart.chartH)) * widget._yMax;
    return v.clamp(0.5, 40.0);
  }

  double get _thresholdY => _ActivityChart.chartH * (1 - widget.thresholdDb / widget._yMax);

  void _dragStart(DragStartDetails d) {
    if ((d.localPosition.dy - _thresholdY).abs() <= 28 && d.localPosition.dy <= _ActivityChart.chartH + 10) {
      _dragging = true;
    }
  }

  void _dragUpdate(DragUpdateDetails d) {
    if (_dragging) widget.onThresholdPreview(_yToDb(d.localPosition.dy));
  }

  void _dragEnd(DragEndDetails d) {
    if (_dragging) widget.onThresholdCommit(widget.thresholdDb);
    _dragging = false;
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onVerticalDragStart: _dragStart,
      onVerticalDragUpdate: _dragUpdate,
      onVerticalDragEnd: _dragEnd,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        height: _ActivityChart.chartH + 3 * _ActivityChart.laneH + _ActivityChart.axisH,
        width: double.infinity,
        child: CustomPaint(
          painter: _ChartPainter(
            windowS: widget.windowS,
            t1: _t1,
            yMax: widget._yMax,
            snrPoints: widget.snrPoints,
            thresholdDb: widget.thresholdDb,
            predictions: widget.predictions,
            events: widget.events,
          ),
        ),
      ),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.windowS,
    required this.t1,
    required this.yMax,
    required this.snrPoints,
    required this.thresholdDb,
    required this.predictions,
    required this.events,
  });

  final int windowS;
  final double t1;
  final double yMax;
  final List<Map<String, dynamic>> snrPoints;
  final double thresholdDb;
  final List<dynamic> predictions;
  final List<TimelineEvent> events;

  static const _sectorColors = {
    'L': Color(0xFF5E9BD6),
    'M': Color(0xFFA3502E),
    'R': Color(0xFF8A8474),
  };

  static const _postureColors = {
    'standing': Color(0xFF4CAF50),
    'walking': Color(0xFF9CCC65),
    'sitting': Color(0xFFFFB74D),
    'lying': Color(0xFF9575CD),
  };

  double get _t0 => t1 - windowS;

  double _x(double ts, double w) => ((ts - _t0) / windowS).clamp(0.0, 1.0) * w;
  double _ySnr(double db) => _ActivityChart.chartH * (1 - db / yMax);

  void _timeGrid(Canvas c, Size s) {
    final paint = Paint()
      ..color = OmiColors.surface3
      ..strokeWidth = 1;
    final text = TextPainter(textDirection: TextDirection.ltr);
    final t0h = ((_t0 / 3600).ceil() * 3600).toDouble();
    final step = windowS <= 3600
        ? 900
        : windowS <= 10800
            ? 3600
            : 7200;
    for (var t = t0h; t <= t1; t += step) {
      final x = _x(t, s.width);
      c.drawLine(Offset(x, 0), Offset(x, _ActivityChart.chartH + 3 * _ActivityChart.laneH), paint);
      final dt = DateTime.fromMillisecondsSinceEpoch((t * 1000).round());
      text.text = TextSpan(
        text: '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}',
        style: TextStyle(color: OmiColors.textSecondary, fontSize: 9),
      );
      text.layout();
      text.paint(c, Offset(x + 3, _ActivityChart.chartH + 3 * _ActivityChart.laneH + 4));
    }
  }

  void _snrArea(Canvas c, Size s) {
    if (snrPoints.length < 2) {
      _label(c, 'no room signal yet — history builds while Room1 runs', const Offset(8, _ActivityChart.chartH / 2 - 6));
      return;
    }
    // Faint per-sector lines under the max envelope.
    for (final d in const ['L', 'M', 'R']) {
      final path = Path();
      var started = false;
      for (final p in snrPoints) {
        final ts = (p['ts'] as num?)?.toDouble();
        final v = (p[d] as num?)?.toDouble();
        if (ts == null || v == null) continue;
        final pt = Offset(_x(ts, s.width), _ySnr(v));
        started ? path.lineTo(pt.dx, pt.dy) : path.moveTo(pt.dx, pt.dy);
        started = true;
      }
      c.drawPath(
          path,
          Paint()
            ..color = _sectorColors[d]!.withValues(alpha: 0.35)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
    // Max envelope: fill + bold line.
    final line = Path();
    final fill = Path();
    var started = false;
    for (final p in snrPoints) {
      final ts = (p['ts'] as num?)?.toDouble();
      if (ts == null) continue;
      var v = 0.0;
      for (final d in const ['L', 'M', 'R']) {
        final sv = (p[d] as num?)?.toDouble() ?? 0;
        if (sv > v) v = sv;
      }
      final pt = Offset(_x(ts, s.width), _ySnr(v));
      if (!started) {
        line.moveTo(pt.dx, pt.dy);
        fill.moveTo(pt.dx, _ActivityChart.chartH);
        fill.lineTo(pt.dx, pt.dy);
        started = true;
      } else {
        line.lineTo(pt.dx, pt.dy);
        fill.lineTo(pt.dx, pt.dy);
      }
    }
    if (!started) return;
    fill.lineTo(_x((snrPoints.last['ts'] as num).toDouble(), s.width), _ActivityChart.chartH);
    fill.close();
    c.drawPath(fill, Paint()..color = OmiColors.accent.withValues(alpha: 0.15));
    c.drawPath(
        line,
        Paint()
          ..color = OmiColors.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
  }

  void _thresholdLine(Canvas c, Size s) {
    final y = _ySnr(thresholdDb);
    final paint = Paint()
      ..color = OmiColors.danger
      ..strokeWidth = 1.5;
    var x = 0.0;
    while (x < s.width) {
      c.drawLine(Offset(x, y), Offset((x + 8).clamp(0, s.width).toDouble(), y), paint);
      x += 14;
    }
    _label(c, 'threshold ${thresholdDb.toStringAsFixed(1)} dB — drag', Offset(4, y - 14), color: OmiColors.danger);
    // Occupied hint: where the max signal sits above the line.
  }

  double _laneY(int i) => _ActivityChart.chartH + i * _ActivityChart.laneH;

  void _laneLabel(Canvas c, int i, String text) => _label(c, text, Offset(4, _laneY(i) + 4));

  void _spans(Canvas c, Size s, int lane, List<(double, double, Color)> spans) {
    for (final (a, b, col) in spans) {
      final x1 = _x(a, s.width);
      final x2 = _x(b < _t0 ? _t0 : b, s.width);
      if (x2 <= x1) continue;
      c.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTRB(x1, _laneY(lane) + 3, x2, _laneY(lane) + _ActivityChart.laneH - 3), const Radius.circular(4)),
        Paint()..color = col.withValues(alpha: 0.75),
      );
    }
  }

  List<(double, double, Color)> _audioSpans() {
    final ev = events.where((e) => e.kind == 'audio').toList()..sort((a, b) => a.ts.compareTo(b.ts));
    final out = <(double, double, Color)>[];
    double? open;
    for (final e in ev) {
      final t = e.ts.millisecondsSinceEpoch / 1000;
      if (e.label.contains('start')) {
        open = t;
      } else if (open != null) {
        out.add((open, t, Colors.redAccent));
        open = null;
      }
    }
    if (open != null) out.add((open, t1, Colors.redAccent));
    return out;
  }

  List<(double, double, Color)> _wearableSpans() {
    final rows = predictions.whereType<Map>().where((p) => p['task'] == 'activity').toList()
      ..sort((a, b) => ((a['ts'] as num?) ?? 0).compareTo((b['ts'] as num?) ?? 0));
    final out = <(double, double, Color)>[];
    for (var i = 0; i < rows.length; i++) {
      final label = '${rows[i]['label']}';
      final col = _postureColors[label];
      final ts = rows[i]['ts'];
      if (col == null || ts is! num) continue;
      final next = i + 1 < rows.length ? rows[i + 1]['ts'] : null;
      out.add((ts.toDouble(), (next is num ? next : t1).toDouble(), col));
    }
    return out;
  }

  void _digitalDots(Canvas c, Size s, int lane) {
    final paint = Paint()..color = OmiColors.accent.withValues(alpha: 0.6);
    for (final e in events.where((e) => e.kind == 'digital')) {
      final t = e.ts.millisecondsSinceEpoch / 1000;
      if (t < _t0 || t > t1) continue;
      c.drawCircle(Offset(_x(t, s.width), _laneY(lane) + _ActivityChart.laneH / 2), 3, paint);
    }
  }

  void _label(Canvas c, String text, Offset at, {Color? color}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color ?? OmiColors.textSecondary, fontSize: 9)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    _timeGrid(canvas, size);
    _snrArea(canvas, size);
    _thresholdLine(canvas, size);
    final lanes = ['audio', 'body', 'digital'];
    for (var i = 0; i < lanes.length; i++) {
      canvas.drawLine(Offset(0, _laneY(i) + _ActivityChart.laneH - 1),
          Offset(size.width, _laneY(i) + _ActivityChart.laneH - 1), Paint()..color = OmiColors.surface3);
      _laneLabel(canvas, i, lanes[i]);
    }
    _spans(canvas, size, 0, _audioSpans());
    _spans(canvas, size, 1, _wearableSpans());
    _digitalDots(canvas, size, 2);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.snrPoints != snrPoints ||
      old.thresholdDb != thresholdDb ||
      old.windowS != windowS ||
      old.events != events ||
      old.predictions != predictions;
}

class _EventRow extends StatelessWidget {
  const _EventRow({required this.event});

  final TimelineEvent event;

  @override
  Widget build(BuildContext context) {
    final asset = _deviceIcon(event.device);
    final t = '${event.ts.hour.toString().padLeft(2, '0')}:${event.ts.minute.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 44, child: Text(t, style: OmiType.footnote.copyWith(color: OmiColors.textSecondary))),
        Container(
          width: 5,
          height: 36,
          margin: const EdgeInsets.only(right: OmiSpacing.sm),
          decoration: BoxDecoration(color: _kindColor(event.kind), borderRadius: BorderRadius.circular(3)),
        ),
        SizedBox(
          width: 22,
          height: 22,
          child: asset.isEmpty
              ? Icon(event.device == 'desktop' ? Icons.desktop_windows : Icons.smartphone,
                  size: 18, color: OmiColors.textPrimary)
              : Image.asset(asset, color: OmiColors.textPrimary),
        ),
        const SizedBox(width: OmiSpacing.sm),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(event.label, style: OmiType.body),
            Text(
              [event.device, if (event.detail != null) event.detail].join(' · '),
              style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
            ),
          ]),
        ),
      ]),
    );
  }
}
