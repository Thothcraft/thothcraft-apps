import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

/// Apache ECharts timeline rendered in a WebView — the same library and
/// option shape the desktop app uses (coverage bar, per-lane event scatter,
/// observation-count line, inside+slider dataZoom for pinch/scroll zoom).
/// `echarts.min.js` is bundled as an asset so the chart works fully offline.
class EdgeTimelineChart extends StatefulWidget {
  const EdgeTimelineChart({
    super.key,
    required this.minutes,
    required this.reports,
    required this.lanes,
    required this.statusColor,
    required this.laneColor,
    this.expandableLanes = const {},
    this.selection,
    this.onSelectMinute,
  });

  /// Timeline minute rows as decoded from `/v1/local/timeline`.
  final List<Map<String, dynamic>> minutes;
  final List<Map<String, dynamic>> reports;

  /// Ordered lane names to render on the category axis.
  final List<String> lanes;

  /// Lanes that render one row per device (`lane/device`) instead of a single
  /// merged row — digital/system/location split per connected device.
  final Set<String> expandableLanes;
  final Color Function(String status) statusColor;
  final Color Function(String lane) laneColor;

  /// Currently selected range in UTC — drawn as a highlight band.
  final (DateTime start, DateTime end)? selection;

  /// Called when a minute column or event dot is tapped. `extend` is true on
  /// double-tap (chart) or long-press (fallback) — grows the selection.
  final void Function(DateTime minute, {bool extend})? onSelectMinute;

  /// Ordered row keys rendered on the category axis — base lanes plus one
  /// `lane/device` row per device seen in an expandable lane.
  static List<String> rowsFor(
      List<String> lanes, List<Map<String, dynamic>> minutes, Set<String> expandableLanes) {
    final devices = <String, Set<String>>{};
    for (final m in minutes) {
      final observations = m['observations'];
      if (observations is! List) continue;
      for (final obs in observations) {
        if (obs is! Map) continue;
        final kind = '${obs['kind']}';
        if (expandableLanes.contains(kind)) {
          (devices[kind] ??= {}).add('${obs['device'] ?? ''}');
        }
      }
    }
    final rows = <String>[];
    for (final lane in lanes) {
      final ds = (devices[lane] ?? const <String>{}).toList()..sort();
      ds.remove('');
      if (ds.isEmpty || !expandableLanes.contains(lane)) {
        rows.add(lane);
      } else {
        rows.addAll(ds.map((d) => '$lane/$d'));
      }
    }
    return rows;
  }

  /// Category label for a row key — `digital/macbook` → `digital · macbook`.
  static String rowLabel(String row) =>
      row.contains('/') ? row.replaceFirst('/', ' · ') : row;

  /// Total widget height matching the grid layout — callers size the
  /// surrounding box to this so device rows don't clip.
  static int heightFor(List<String> lanes, List<Map<String, dynamic>> minutes,
      Set<String> expandableLanes) {
    final rows = rowsFor(lanes, minutes, expandableLanes).length.clamp(5, 20);
    return 140 + 18 * rows;
  }

  @override
  State<EdgeTimelineChart> createState() => _EdgeTimelineChartState();
}

class _EdgeTimelineChartState extends State<EdgeTimelineChart> {
  WebViewController? _controller;
  bool _ready = false;
  bool _webViewFailed = false;

  @override
  void initState() {
    super.initState();
    if (WebViewPlatform.instance == null) {
      // No WebView implementation (unit tests, headless targets) — fall back
      // to a native minute strip with the same tap semantics.
      _webViewFailed = true;
      return;
    }
    _boot();
  }

  Future<void> _boot() async {
    try {
      await _startWebView();
    } catch (_) {
      if (mounted) setState(() => _webViewFailed = true);
    }
  }

  Future<void> _startWebView() async {
    final source = await rootBundle.loadString('assets/vendor/echarts.min.js');
    if (!mounted) return;
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent)
      ..addJavaScriptChannel(
        'TimelineTap',
        onMessageReceived: (message) {
          final onSelect = widget.onSelectMinute;
          if (onSelect == null) return;
          try {
            final data = jsonDecode(message.message) as Map;
            final ts = DateTime.tryParse('${data['minute']}');
            if (ts != null) onSelect(ts, extend: data['extend'] == true);
          } catch (_) {}
        },
      )
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (request) => NavigationDecision.prevent,
      ))
      ..loadHtmlString(_html(source));
    setState(() {
      _controller = controller;
      _ready = true;
    });
    _push();
  }

  @override
  void didUpdateWidget(EdgeTimelineChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    _push();
  }

  final _fns = <String>[];

  void _push() {
    final controller = _controller;
    if (controller == null) return;
    _fns.clear();
    var option = jsonEncode(_option());
    for (var i = 0; i < _fns.length; i++) {
      option = option.replaceAll('"__FN${i}__"', _fns[i]);
    }
    controller.runJavaScript('window.applyOption($option);');
  }

  static String _css(Color color) => '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}';

  /// Row key for an observation: expandable lanes get one row per device.
  String _rowOf(Map obs) {
    final kind = '${obs['kind']}';
    if (widget.expandableLanes.contains(kind) && '${obs['device'] ?? ''}'.isNotEmpty) {
      return '$kind/${obs['device']}';
    }
    return kind;
  }

  List<String> _rows() =>
      EdgeTimelineChart.rowsFor(widget.lanes, widget.minutes, widget.expandableLanes);

  String _rowLabel(String row) => EdgeTimelineChart.rowLabel(row);

  int get _eventsHeight => 18 * _rows().length.clamp(5, 20);

  Map<String, dynamic> _option() {
    final lanes = _rows();
    final laneIndex = {for (var i = 0; i < lanes.length; i++) lanes[i]: i};
    final coverage = <Map<String, dynamic>>[];
    final events = <Map<String, dynamic>>[];
    final counts = <List<dynamic>>[];
    final reportMarks = <Map<String, dynamic>>[];
    for (final m in widget.minutes) {
      final ts = DateTime.tryParse('${m['minute']}');
      if (ts == null) continue;
      final t = ts.millisecondsSinceEpoch;
      final status = '${m['status']}';
      coverage.add({
        'value': [t, 1],
        'minute': ts.toUtc().toIso8601String(),
        'itemStyle': {'color': _css(widget.statusColor(status))},
      });
      counts.add([t, m['observation_count'] ?? 0]);
      final observations = m['observations'];
      if (observations is List) {
        var i = 0;
        for (final obs in observations) {
          if (obs is! Map) continue;
          final lane = laneIndex[_rowOf(obs)] ?? laneIndex['other'];
          if (lane == null) continue;
          events.add({
            'value': [t + i * 7000, lane],
            'minute': ts.toUtc().toIso8601String(),
            'obsLabel': '${obs['label'] ?? ''}',
            'itemStyle': {'color': _css(widget.laneColor('${obs['kind']}'))},
          });
          i++;
        }
      }
    }
    for (final report in widget.reports) {
      final ts = DateTime.tryParse('${report['start']}');
      if (ts != null) {
        reportMarks.add({'xAxis': ts.millisecondsSinceEpoch});
      }
    }
    final selection = widget.selection;
    final markArea = selection == null
        ? null
        : {
            'silent': true,
            'itemStyle': {'color': 'rgba(56,189,248,0.18)'},
            'data': [
              [
                {'xAxis': selection.$1.millisecondsSinceEpoch},
                {'xAxis': selection.$2.millisecondsSinceEpoch},
              ],
            ],
          };
    return {
      'backgroundColor': 'transparent',
      'animation': false,
      'grid': [
        {'left': 96, 'right': 16, 'top': 8, 'height': 26},
        {'left': 96, 'right': 16, 'top': 44, 'height': _eventsHeight},
        {'left': 96, 'right': 16, 'top': 54 + _eventsHeight, 'height': 52},
      ],
      'xAxis': [
        {
          'type': 'time',
          'gridIndex': 0,
          'axisLabel': {'show': false},
          'axisTick': {'show': false},
          'axisLine': {'show': false}
        },
        {
          'type': 'time',
          'gridIndex': 1,
          'axisLabel': {'show': false},
          'axisTick': {'show': false},
          'axisLine': {'show': false}
        },
        {
          'type': 'time',
          'gridIndex': 2,
          'axisLabel': {'color': '#71717a', 'fontSize': 10},
          'axisLine': {
            'lineStyle': {'color': '#3f3f46'}
          },
        },
      ],
      'yAxis': [
        {'type': 'value', 'gridIndex': 0, 'show': false, 'min': 0, 'max': 1},
        {
          'type': 'category',
          'gridIndex': 1,
          'data': lanes.map(_rowLabel).toList(),
          'axisLabel': {'color': '#a1a1aa', 'fontSize': 10},
          'axisTick': {'show': false},
          'axisLine': {'show': false},
          'splitLine': {'show': false},
        },
        {
          'type': 'value',
          'gridIndex': 2,
          'axisLabel': {'color': '#71717a', 'fontSize': 10},
          'splitLine': {
            'lineStyle': {'color': '#27272a'}
          },
        },
      ],
      'dataZoom': [
        {
          'type': 'inside',
          'xAxisIndex': [0, 1, 2]
        },
        {
          'type': 'slider',
          'xAxisIndex': [0, 1, 2],
          'height': 14,
          'bottom': 2,
          'borderColor': '#3f3f46',
          'backgroundColor': 'transparent',
          'textStyle': {'color': '#71717a'},
        },
      ],
      'series': [
        {
          'name': 'coverage',
          'type': 'bar',
          'stack': 'cov',
          'barWidth': '60%',
          'data': coverage,
          'xAxisIndex': 0,
          'yAxisIndex': 0,
          if (markArea != null) 'markArea': markArea,
          'tooltip': {
            'formatter': _tooltipJs('function(p){return p.data.minute+"<br/>"+p.value[0];}'),
          },
        },
        {
          'name': 'events',
          'type': 'scatter',
          'symbolSize': 7,
          'data': events,
          'xAxisIndex': 1,
          'yAxisIndex': 1,
          'tooltip': {
            'formatter': _tooltipJs(
                'function(p){var l=${jsonEncode(lanes.map(_rowLabel).toList())};return new Date(p.data.value[0]).toLocaleTimeString()+" — "+l[p.data.value[1]]+"<br/>"+(p.data.obsLabel||"");}'),
          },
        },
        {
          'name': 'count',
          'type': 'line',
          'smooth': true,
          'showSymbol': false,
          'data': counts,
          'xAxisIndex': 2,
          'yAxisIndex': 2,
          'lineStyle': {'color': '#38bdf8'},
          'areaStyle': {'color': 'rgba(56,189,248,0.15)'},
        },
        {
          'name': 'reports',
          'type': 'scatter',
          'symbol': 'diamond',
          'symbolSize': 9,
          'data': reportMarks
              .map((m) => {
                    'value': [m['xAxis'], 0.5]
                  })
              .toList(),
          'xAxisIndex': 0,
          'yAxisIndex': 0,
          'itemStyle': {'color': '#f59e0b'},
          'tooltip': {'formatter': _tooltipJs('function(){return "Report";}')},
        },
      ],
    };
  }

  /// ECharts formatter functions can't cross jsonEncode — register them in
  /// [_fns] and emit a sentinel string that [_push] swaps for raw JS.
  String _tooltipJs(String fn) {
    _fns.add(fn);
    return '__FN${_fns.length - 1}__';
  }

  String _html(String echartsSrc) => '''
<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body{margin:0;padding:0;background:transparent;height:100%;overflow:hidden}#c{height:100%}</style>
</head><body><div id="c"></div>
<script>$echartsSrc</script>
<script>
var chart = echarts.init(document.getElementById('c'), null, {renderer:'canvas'});
window.applyOption = function(o){ chart.setOption(o, {notMerge:true}); };
chart.on('click', function(p){
  if (p.data && p.data.minute) TimelineTap.postMessage(JSON.stringify({minute:p.data.minute}));
});
chart.on('dblclick', function(p){
  if (p.data && p.data.minute) TimelineTap.postMessage(JSON.stringify({minute:p.data.minute, extend:true}));
});
window.addEventListener('resize', function(){ chart.resize(); });
</script></body></html>''';

  /// Fallback minute strip used when no WebView implementation exists —
  /// keeps tap/extend selection semantics identical to chart clicks.
  Widget _fallback(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final m in widget.minutes.reversed)
            () {
              final at = DateTime.tryParse('${m['minute']}');
              if (at == null) return const SizedBox.shrink();
              final status = '${m['status']}';
              final inRange = widget.selection != null &&
                  !at.toUtc().isBefore(widget.selection!.$1) &&
                  at.toUtc().isBefore(widget.selection!.$2);
              return InkWell(
                key: ValueKey(at),
                onTap: () => widget.onSelectMinute?.call(at, extend: false),
                onLongPress: () => widget.onSelectMinute?.call(at, extend: true),
                child: Container(
                  width: 10,
                  margin: const EdgeInsets.all(1),
                  decoration: BoxDecoration(
                    color: inRange ? colors.primary : widget.statusColor(status),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              );
            }(),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_webViewFailed) return _fallback(context);
    final controller = _controller;
    if (!_ready || controller == null) {
      return SizedBox(height: EdgeTimelineChart.heightFor(widget.lanes, widget.minutes, widget.expandableLanes).toDouble());
    }
    return WebViewWidget(controller: controller);
  }
}
