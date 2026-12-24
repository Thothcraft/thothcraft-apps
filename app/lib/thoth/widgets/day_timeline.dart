/// Day timeline — a port of the desktop `DayTimeline`
/// (`desktop/windows/src/renderer/src/components/edge/DayTimeline.tsx`):
/// same lanes, kind→lane mapping, 15-minute bins, per-device rows for
/// Digital/System/Location, Layers/Graph/Pins/Reports modes, minute focus and
/// an event list whose details render as statistics.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'package:omi/utils/off_ui_isolate.dart';

typedef TimelineLoader = Future<http.Response?> Function(DateTime end, int minutes);

const timelineLanes = [
  'Voice',
  'Digital',
  'Physical',
  'Occupancy',
  'Activity',
  'Location',
  'Calendar',
  'Tasks',
  'Pins',
  'System',
];

const laneColors = <String, Color>{
  'Voice': Color(0xFF91C6FB),
  'Digital': Color(0xFFB9A4FF),
  'Physical': Color(0xFF86DFC0),
  'Occupancy': Color(0xFF86DFC0),
  'Activity': Color(0xFF5EEAD4),
  'Location': Color(0xFF8DD5DE),
  'Calendar': Color(0xFFEDC295),
  'Tasks': Color(0xFFE4A8CC),
  'Pins': Color(0xFFFFD776),
  'System': Color(0xFFA3AABD),
};

/// Lanes rendered as one row per connected device (`lane/device`).
const expandableLanes = {'Digital', 'System', 'Location'};

String laneFor(String kind) {
  bool has(String pattern) => RegExp(pattern, caseSensitive: false).hasMatch(kind);
  if (has(r'pin|note')) return 'Pins';
  if (has(r'calendar|meeting')) return 'Calendar';
  if (has(r'agent|task|routine')) return 'Tasks';
  if (has(r'audio|speech|transcript|voice')) return 'Voice';
  if (has(r'gps|location')) return 'Location';
  if (has(r'occupancy')) return 'Occupancy';
  if (has(r'activity')) return 'Activity';
  if (has(r'room|sensor|radar|motion|presence|wearable|physical|wireless|imu|ble\b')) return 'Physical';
  if (has(r'browser|digital|screen|file|window|app')) return 'Digital';
  return 'System';
}

/// Brain caps a response at 1,440 minutes; a local day can be 25 h.
List<({DateTime end, int minutes})> dayRequests(DateTime dayStart, DateTime dayEnd, DateTime now) {
  final out = <({DateTime end, int minutes})>[];
  final nowMinute = DateTime.fromMillisecondsSinceEpoch((now.millisecondsSinceEpoch ~/ 60000 + 1) * 60000);
  var end = nowMinute.isBefore(dayEnd) ? nowMinute : dayEnd;
  while (end.isAfter(dayStart)) {
    final minutes = end.difference(dayStart).inMinutes.clamp(1, 1440);
    out.add((end: end.toUtc(), minutes: minutes));
    end = end.subtract(Duration(minutes: minutes));
  }
  return out;
}

String rowOf(Map<String, dynamic> event) {
  final lane = laneFor('${event['kind'] ?? ''}');
  final device = '${event['device'] ?? ''}';
  return expandableLanes.contains(lane) && device.isNotEmpty ? '$lane/$device' : lane;
}

/// Occupancy state carried by an event label ("Room occupied"/"Room empty").
bool? occupiedOf(Map<String, dynamic> event) {
  if (laneFor('${event['kind'] ?? ''}') != 'Occupancy') return null;
  final label = '${event['label'] ?? ''}'.toLowerCase();
  if (label.contains('empty')) return false;
  if (label.contains('occupied')) return true;
  return null;
}

/// Flattened statistics from a JSON `detail` (`snr_db.R` → 7.9); null when
/// the detail is plain text.
List<MapEntry<String, String>>? detailStats(String? detail) {
  if (detail == null || detail.isEmpty) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(detail);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final rows = <MapEntry<String, String>>[];
  String fmt(Object? v) => switch (v) {
        final double d => d.abs() >= 100 ? d.toStringAsFixed(0) : d.toStringAsFixed(d.abs() >= 10 ? 1 : 3),
        final List l when l.every((e) => e is num) => l.map(fmt).join(', '),
        _ => '$v',
      };
  void walk(String prefix, Object? value, int depth) {
    if (value is Map && depth < 3) {
      for (final entry in value.entries) {
        walk(prefix.isEmpty ? '${entry.key}' : '$prefix.${entry.key}', entry.value, depth + 1);
      }
    } else if (value != null) {
      rows.add(MapEntry(prefix.replaceAll('_', ' '), fmt(value)));
    }
  }

  walk('', decoded, 0);
  return rows;
}

class DayTimeline extends StatefulWidget {
  const DayTimeline({super.key, required this.load, this.onPin, this.onChat, this.active = true});

  final TimelineLoader load;

  /// Saves a pin note; returns once the observation is stored.
  final Future<void> Function(DateTime at, String text)? onPin;

  /// Chat about one focused minute.
  final void Function(DateTime start, DateTime end)? onChat;
  final bool active;

  @override
  State<DayTimeline> createState() => _DayTimelineState();
}

enum _Mode { layers, graph, pins, reports }

class _DayTimelineState extends State<DayTimeline> with WidgetsBindingObserver {
  static const _bin = Duration(minutes: 15);
  DateTime _day = DateUtils.dateOnly(DateTime.now());
  _Mode _mode = _Mode.layers;
  String? _layer;
  DateTime? _focus;
  int _limit = 50;
  List<Map<String, dynamic>> _events = [];
  List<Map<String, dynamic>> _reports = [];
  int _missing = 0;
  bool _truncated = false;
  bool _loading = false;
  String? _error;
  DateTime _asOf = DateTime.now();
  Timer? _poll;
  final _expanded = <String>{};

  DateTime get _dayEnd => DateTime(_day.year, _day.month, _day.day + 1);
  bool get _isToday => DateUtils.isSameDay(_day, DateTime.now());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _poll = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_isToday && widget.active && mounted && TickerMode.valuesOf(context).enabled) unawaited(_load());
    });
    unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _isToday) unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    final day = _day;
    setState(() => _loading = true);
    try {
      final now = DateTime.now();
      final chunks = await Future.wait(dayRequests(day, _dayEnd, now).map((r) async {
        final response = await widget.load(r.end, r.minutes);
        if (response?.statusCode != 200) throw StateError('Timeline request failed (${response?.statusCode})');
        final bytes = response!.bodyBytes;
        return offUiIsolate(() => jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
            size: bytes.length, threshold: 32 * 1024, debugName: 'day_timeline_parse');
      }));
      if (!mounted || day != _day) return;
      final events = <Map<String, dynamic>>[];
      final reports = <String, Map<String, dynamic>>{};
      var missing = 0;
      for (final chunk in chunks) {
        for (final minute in (chunk['minutes'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
          if (minute['status'] == 'missing') missing++;
          events.addAll((minute['observations'] as List? ?? const []).whereType<Map<String, dynamic>>());
        }
        for (final report in (chunk['reports'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
          reports['${report['start']}'] = report;
        }
      }
      final start = day, end = _dayEnd;
      events.retainWhere((e) {
        final t = DateTime.tryParse('${e['ts']}')?.toLocal();
        return t != null && !t.isBefore(start) && t.isBefore(end);
      });
      events.sort((a, b) => '${b['ts']}'.compareTo('${a['ts']}'));
      setState(() {
        _events = events;
        _reports = reports.values.toList()..sort((a, b) => '${a['start']}'.compareTo('${b['start']}'));
        _missing = missing;
        _truncated = chunks.any((c) => c['truncated'] == true);
        _asOf = now;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _switchDay(DateTime day) {
    final today = DateUtils.dateOnly(DateTime.now());
    if (day.isAfter(today)) return;
    setState(() {
      _day = DateUtils.dateOnly(day);
      _focus = null;
      _limit = 50;
      _events = [];
      _reports = [];
    });
    unawaited(_load());
  }

  DateTime _ts(Map<String, dynamic> e) => DateTime.parse('${e['ts']}').toLocal();
  String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  void _choose(DateTime t) => setState(() => _focus = DateTime(t.year, t.month, t.day, t.hour, t.minute));

  List<Map<String, dynamic>> get _filtered => _events.where((e) {
        final lane = laneFor('${e['kind'] ?? ''}');
        if (_mode == _Mode.pins) return lane == 'Pins';
        final t = _ts(e);
        final focus = _focus;
        return (_layer == null || lane == _layer) &&
            (focus == null || (!t.isBefore(focus) && t.isBefore(focus.add(const Duration(minutes: 1)))));
      }).toList();

  Future<void> _pin() async {
    final onPin = widget.onPin;
    if (onPin == null) return;
    final at = _focus ?? (_isToday ? DateTime.now() : DateTime(_day.year, _day.month, _day.day, 12));
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Pin a note · ${_clock(at)}'),
        content: TextField(controller: controller, autofocus: true, maxLength: 500, maxLines: 3),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Save pin')),
        ],
      ),
    );
    controller.dispose();
    if (text == null || text.isEmpty || !mounted) return;
    try {
      await onPin(at, text);
      if (!mounted) return;
      setState(() => _mode = _Mode.pins);
      await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Pin was not saved. Check the connection and timeline write access.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final filtered = _filtered;
    final reports = _mode == _Mode.reports;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          IconButton(
            key: const Key('day_timeline_previous'),
            tooltip: 'Previous day',
            icon: const Icon(Icons.chevron_left),
            onPressed: () => _switchDay(_day.subtract(const Duration(days: 1))),
          ),
          TextButton.icon(
            icon: const Icon(Icons.calendar_today_outlined, size: 16),
            label: Text(MaterialLocalizations.of(context).formatShortDate(_day)),
            onPressed: () async {
              final picked = await showDatePicker(
                  context: context, initialDate: _day, firstDate: DateTime(2020), lastDate: DateTime.now());
              if (picked != null) _switchDay(picked);
            },
          ),
          IconButton(
            tooltip: 'Next day',
            icon: const Icon(Icons.chevron_right),
            onPressed: _isToday ? null : () => _switchDay(_day.add(const Duration(days: 1))),
          ),
          if (!_isToday) TextButton(onPressed: () => _switchDay(DateTime.now()), child: const Text('Today')),
          const Spacer(),
          if (_loading) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
        ]),
        SegmentedButton<_Mode>(
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          segments: const [
            ButtonSegment(value: _Mode.layers, label: Text('Layers')),
            ButtonSegment(value: _Mode.graph, label: Text('Graph')),
            ButtonSegment(value: _Mode.pins, label: Text('Pins')),
            ButtonSegment(value: _Mode.reports, label: Text('Reports')),
          ],
          selected: {_mode},
          onSelectionChanged: (s) => setState(() => _mode = s.first),
        ),
        const SizedBox(height: 8),
        if (!reports && _mode != _Mode.pins) _chart(theme),
        Row(children: [
          Expanded(
            child: Text(
              reports
                  ? 'Day reports · All devices'
                  : '${filtered.length} events${_missing > 0 ? ' · $_missing missing minutes' : ''}',
              style: theme.textTheme.bodySmall,
            ),
          ),
          if ((_focus != null || _layer != null) && !reports && _mode != _Mode.pins)
            TextButton(
              onPressed: () => setState(() {
                _focus = null;
                _layer = null;
              }),
              child: const Text('Clear filters'),
            ),
          if (_focus != null && widget.onChat != null)
            IconButton(
              key: const Key('day_timeline_chat'),
              tooltip: 'Chat about this minute',
              icon: const Icon(Icons.chat_bubble_outline),
              onPressed: () => widget.onChat!(_focus!, _focus!.add(const Duration(minutes: 1))),
            ),
          IconButton(tooltip: 'Refresh day', icon: const Icon(Icons.refresh), onPressed: _load),
          if (widget.onPin != null)
            IconButton(
              tooltip: 'Pin note',
              icon: const Icon(Icons.push_pin_outlined),
              onPressed: _focus != null && _focus!.isAfter(_asOf) ? null : _pin,
            ),
        ]),
        if (_error != null)
          Row(children: [
            Expanded(child: Text(_error!, style: TextStyle(color: theme.colorScheme.error))),
            TextButton(onPressed: _load, child: const Text('Retry')),
          ]),
        if (_truncated) const Text('This day exceeds the server limit. Older observations may be missing.'),
        if (reports) ..._reportList(theme) else ..._eventList(theme, filtered),
      ],
    );
  }

  Widget _chart(ThemeData theme) {
    final start = _day, end = _dayEnd;
    final bins = (end.difference(start).inMinutes / _bin.inMinutes).ceil();
    final cells = List.generate(bins, (_) => <String, ({DateTime first, bool? occupied})>{});
    final counts = List.filled(bins, 0);
    final devices = <String, Set<String>>{};
    for (final event in _events.reversed) {
      final t = _ts(event);
      final i = t.difference(start).inMinutes ~/ _bin.inMinutes;
      if (i < 0 || i >= bins) continue;
      final lane = laneFor('${event['kind'] ?? ''}');
      final row = rowOf(event);
      if (expandableLanes.contains(lane)) devices.putIfAbsent(lane, () => {}).add('${event['device']}');
      final prior = cells[i][row];
      cells[i][row] = (first: prior?.first ?? t, occupied: occupiedOf(event) ?? prior?.occupied);
      if (_layer == null || lane == _layer) counts[i]++;
    }
    final rows = [
      for (final lane in timelineLanes)
        if (expandableLanes.contains(lane) && (devices[lane]?.isNotEmpty ?? false))
          for (final device in (devices[lane]!.toList()..sort())) '$lane/$device'
        else
          lane,
    ];
    final marker = _focus ?? (_isToday ? _asOf : null);
    final markerX = marker == null ? null : marker.difference(start).inSeconds / end.difference(start).inSeconds;
    const labelWidth = 104.0;
    Widget plot(Widget child) => Expanded(
          child: LayoutBuilder(builder: (context, c) {
            return Stack(children: [
              child,
              if (markerX != null && markerX >= 0 && markerX <= 1)
                Positioned(
                    left: markerX * c.maxWidth - 0.5,
                    top: 0,
                    bottom: 0,
                    child: Container(width: 1.5, color: theme.colorScheme.onSurface)),
            ]);
          }),
        );
    void tapBin(TapUpDetails d, double width, bool Function(int) has, DateTime Function(int) firstOf) {
      final i = (d.localPosition.dx / width * bins).floor().clamp(0, bins - 1);
      if (has(i)) _choose(firstOf(i));
    }

    final peak = counts.fold<int>(0, (a, b) => a > b ? a : b);
    final muted = theme.colorScheme.surfaceContainerHighest;
    return Column(children: [
      Row(children: [
        SizedBox(
          width: labelWidth,
          child: TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
            onPressed: () => setState(() => _layer = null),
            child: Text('All layers', style: theme.textTheme.labelSmall),
          ),
        ),
        Expanded(
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            for (final tick in ['00:00', '06:00', '12:00', '18:00', '24:00'])
              Text(tick, style: theme.textTheme.labelSmall),
          ]),
        ),
      ]),
      if (_mode == _Mode.graph)
        Row(children: [
          SizedBox(width: labelWidth, child: Text('Peak $peak\nper 15 min', style: theme.textTheme.labelSmall)),
          plot(LayoutBuilder(
            builder: (context, c) => GestureDetector(
              onTapUp: (d) => tapBin(d, c.maxWidth, (i) => counts[i] > 0, (i) {
                final firsts = cells[i].entries
                    .where((e) => _layer == null || e.key.split('/').first == _layer)
                    .map((e) => e.value.first);
                return firsts.reduce((a, b) => a.isBefore(b) ? a : b);
              }),
              child: CustomPaint(
                size: Size(c.maxWidth, 90),
                painter: _BarsPainter(counts, peak, laneColors[_layer] ?? theme.colorScheme.primary, muted),
              ),
            ),
          )),
        ])
      else
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 1.5),
            child: Row(children: [
              SizedBox(
                width: labelWidth,
                child: InkWell(
                  onTap: () => setState(() {
                    final lane = row.split('/').first;
                    _layer = _layer == lane ? null : lane;
                  }),
                  child: Row(children: [
                    Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(color: laneColors[row.split('/').first], shape: BoxShape.circle)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(row.replaceFirst('/', ' · '),
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall
                              ?.copyWith(fontWeight: _layer == row.split('/').first ? FontWeight.bold : null)),
                    ),
                  ]),
                ),
              ),
              plot(LayoutBuilder(
                builder: (context, c) => GestureDetector(
                  key: ValueKey('day_timeline_row_$row'),
                  onTapUp: (d) => tapBin(d, c.maxWidth, (i) => cells[i].containsKey(row), (i) {
                    setState(() => _layer = row.split('/').first);
                    return cells[i][row]!.first;
                  }),
                  child: Opacity(
                    opacity: _layer == null || _layer == row.split('/').first ? 1 : 0.35,
                    child: CustomPaint(
                      size: Size(c.maxWidth, 16),
                      painter: _RowPainter(
                        [for (final cell in cells) cell[row] == null ? null : (cell[row]!.occupied,)],
                        laneColors[row.split('/').first]!,
                        muted,
                      ),
                    ),
                  ),
                ),
              )),
            ]),
          ),
      Row(children: [
        SizedBox(
          width: labelWidth,
          child: Text(
            _focus != null ? _clock(_focus!) : marker == null ? 'Full day' : 'Now ${_clock(marker)}',
            style: theme.textTheme.labelSmall,
          ),
        ),
        Expanded(
          child: Slider(
            min: 0,
            max: (end.difference(start).inMinutes - 1).toDouble(),
            value: (marker == null ? 0 : marker.difference(start).inMinutes)
                .clamp(0, end.difference(start).inMinutes - 1)
                .toDouble(),
            onChanged: (v) => _choose(start.add(Duration(minutes: v.round()))),
          ),
        ),
      ]),
    ]);
  }

  List<Widget> _eventList(ThemeData theme, List<Map<String, dynamic>> filtered) => [
        if (filtered.isEmpty && !_loading && _error == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text('No ${_mode == _Mode.pins ? 'pins' : 'events'} in this selection.'),
          ),
        for (final event in filtered.take(_limit)) _eventTile(theme, event),
        if (filtered.length > _limit)
          TextButton(onPressed: () => setState(() => _limit += 50), child: const Text('Show more')),
      ];

  Widget _eventTile(ThemeData theme, Map<String, dynamic> event) {
    final key = '${event['device']}|${event['id']}';
    final detail = event['detail'] is String ? event['detail'] as String : null;
    final stats = detailStats(detail);
    final open = _expanded.contains(key);
    final lane = laneFor('${event['kind'] ?? ''}');
    final occupied = occupiedOf(event);
    return InkWell(
      key: ValueKey('day_timeline_event_$key'),
      onTap: detail == null
          ? null
          : () => setState(() => open ? _expanded.remove(key) : _expanded.add(key)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 44, child: Text(_clock(_ts(event)), style: theme.textTheme.labelSmall)),
          Padding(
            padding: const EdgeInsets.only(top: 4, right: 8),
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: occupied == false ? Colors.transparent : laneColors[lane],
                border: Border.all(color: laneColors[lane]!),
                shape: BoxShape.circle,
              ),
            ),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${event['label']}', style: theme.textTheme.bodyMedium),
              Text(
                [
                  event['device'],
                  event['kind'],
                  if (event['confidence'] case final num c) '${(c * 100).round()}%',
                  if (event['kind'] == 'note.pin') event['source_id'],
                ].whereType<Object>().join(' · '),
                style: theme.textTheme.bodySmall,
              ),
              if (detail != null && !open)
                Text(stats == null ? 'Details' : 'Details · ${stats.length} values',
                    style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.primary)),
              if (open && stats == null) SelectableText(detail!),
              if (open && stats != null)
                Table(
                  columnWidths: const {0: FlexColumnWidth(1.2), 1: FlexColumnWidth(1)},
                  children: [
                    for (final row in stats)
                      TableRow(children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 1),
                          child: Text(row.key, style: theme.textTheme.bodySmall),
                        ),
                        Text(row.value, style: theme.textTheme.bodySmall?.copyWith(fontFeatures: const [
                          FontFeature.tabularFigures(),
                        ])),
                      ]),
                  ],
                ),
            ]),
          ),
        ]),
      ),
    );
  }

  List<Widget> _reportList(ThemeData theme) => [
        if (_reports.isEmpty && !_loading) const Text('No reports for this day.'),
        for (final r in _reports)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              '${_clock(DateTime.parse('${r['start']}').toLocal())} – ${_clock(DateTime.parse('${r['end']}').toLocal())}'
              ' · ${r['summary'] ?? r['status']}',
              style: theme.textTheme.bodyMedium,
            ),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final entry in ((r['fields'] as Map?) ?? const {}).entries)
                Text('${'${entry.key}'.replaceAll('_', ' ')} · ${entry.value}'),
              for (final s in [...(r['activities'] as List? ?? const []), ...(r['insights'] as List? ?? const [])])
                Text('$s'),
              for (final s in (r['uncertainty'] as List? ?? const []))
                Text('Uncertain · $s', style: theme.textTheme.bodySmall),
            ],
          ),
      ];
}

class _RowPainter extends CustomPainter {
  _RowPainter(this.cells, this.color, this.track);

  /// One entry per bin: null = no events, `(occupied,)` otherwise.
  final List<(bool?,)?> cells;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / cells.length;
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(3)), Paint()..color = track);
    for (var i = 0; i < cells.length; i++) {
      final cell = cells[i];
      if (cell == null) continue;
      final rect = Rect.fromLTWH(i * w, 0, w + 0.4, size.height);
      canvas.drawRect(rect, Paint()..color = cell.$1 == false ? color.withValues(alpha: 0.3) : color);
    }
  }

  @override
  bool shouldRepaint(_RowPainter old) => old.cells != cells || old.color != color;
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.counts, this.peak, this.color, this.track);
  final List<int> counts;
  final int peak;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / counts.length;
    canvas.drawRect(Offset.zero & size, Paint()..color = track.withValues(alpha: 0.4));
    for (var i = 0; i < counts.length; i++) {
      if (counts[i] == 0) continue;
      final h = size.height * counts[i] / (peak == 0 ? 1 : peak);
      canvas.drawRect(Rect.fromLTWH(i * w + 0.5, size.height - h, w - 1, h), Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => old.counts != counts || old.peak != peak || old.color != color;
}
