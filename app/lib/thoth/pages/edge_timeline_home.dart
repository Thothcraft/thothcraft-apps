import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'package:omi/backend/http/api/messages.dart';
import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/pages/chat/chat_route.dart';
import 'package:omi/pages/chat/page.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/utils/off_ui_isolate.dart';
import 'package:omi/widgets/home_bottom_bar.dart';

class EdgeTimelineHome extends StatefulWidget {
  const EdgeTimelineHome({
    super.key,
    required this.onUnsupported,
    required this.openConversations,
    this.loadTimeline = _fetchTimeline,
  });

  final VoidCallback onUnsupported;
  final VoidCallback openConversations;
  final Future<http.Response?> Function(DateTime? end) loadTimeline;

  @override
  State<EdgeTimelineHome> createState() => _EdgeTimelineHomeState();
}

const _window = Duration(hours: 1);

Future<http.Response?> _fetchTimeline(DateTime? end) async {
  final baseUrl = Env.apiBaseUrl;
  if (baseUrl == null) throw const FormatException();
  final base = Uri.parse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/');
  final uri = base.resolve('v1/local/timeline').replace(queryParameters: {
    'minutes': '${_window.inMinutes}',
    if (end != null) 'end': end.toUtc().toIso8601String(),
  });
  return makeApiCall(
    url: uri.toString(),
    headers: const {},
    method: 'GET',
    body: '',
    signOutOn401: false,
  );
}

class _EdgeTimelineHomeState extends State<EdgeTimelineHome> with WidgetsBindingObserver {
  static const _minuteWidths = [36.0, 60.0, 96.0];
  static const _knownLanes = {
    'location',
    'occupancy',
    'physical',
    'radar',
    'csi',
    'wearable',
    'audio',
    'speech',
    'digital',
    'application',
    'screen',
    'wireless',
    'environment',
    'smart_home',
    'agent',
    'system',
  };
  static const _otherLane = 'other';

  final _horizontal = ScrollController();
  List<Map<String, dynamic>> _minutes = [];
  List<Map<String, dynamic>> _reports = [];
  DateTime? _end;
  DateTime? _selected;
  DateTime? _rangeEnd;
  String? _lane;
  int _zoom = 1;
  bool _loading = false;
  bool _offline = false;
  bool _initial = true;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startPolling();
    unawaited(_load());
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_end == null && TickerMode.valuesOf(context).enabled) unawaited(_load());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startPolling();
      if (_end == null) unawaited(_load());
    } else {
      _poll?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _horizontal.dispose();
    super.dispose();
  }

  static List<Map<String, dynamic>> _rows(Object? value) {
    if (value is! List) throw const FormatException();
    return value.cast<Map<String, dynamic>>();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final response = await widget.loadTimeline(_end);
      if (!mounted) return;
      if (response?.statusCode == 404 && _initial) {
        widget.onUnsupported();
        return;
      }
      if (response?.statusCode != 200) throw const FormatException();
      final bytes = response!.bodyBytes;
      final body = await offUiIsolate(
        () => jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
        size: bytes.length,
        threshold: 32 * 1024,
        debugName: 'edge_timeline_parse',
      );
      if (!mounted) return;
      final minutes = _rows(body['minutes']).reversed.toList();
      final reports = _rows(body['reports']);
      final follow = _initial || (_end == null && _horizontal.hasClients && _horizontal.position.extentAfter < 2);
      setState(() {
        _minutes = minutes;
        _reports = reports;
        _offline = false;
        _initial = false;
      });
      if (follow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _horizontal.hasClients) _horizontal.jumpTo(_horizontal.position.maxScrollExtent);
        });
      }
    } catch (_) {
      if (mounted) setState(() => _offline = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showWindow(DateTime? end) async {
    if (_loading) return;
    setState(() {
      _end = end;
      _selected = null;
      _rangeEnd = null;
      _minutes = [];
      _reports = [];
    });
    await _load();
    if (mounted && _horizontal.hasClients) _horizontal.jumpTo(_horizontal.position.maxScrollExtent);
  }

  DateTime _liveEnd() {
    final now = DateTime.now().toUtc();
    return DateTime.utc(now.year, now.month, now.day, now.hour, now.minute + 1);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final localEnd = _end?.toLocal() ?? now;
    final date = await showDatePicker(
      context: context,
      initialDate: localEnd,
      firstDate: DateTime(2020),
      lastDate: now,
    );
    if (!mounted || date == null) return;
    final dayEnd = DateTime(date.year, date.month, date.day + 1);
    await _showWindow(dayEnd.isAfter(now) ? null : dayEnd);
  }

  String _time(DateTime at) => MaterialLocalizations.of(context).formatTimeOfDay(
        TimeOfDay.fromDateTime(at.toLocal()),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );

  void _select(DateTime at, {bool extend = false}) {
    setState(() {
      if (extend && _selected != null) {
        _rangeEnd = at;
      } else {
        _selected = at;
        _rangeEnd = null;
      }
    });
  }

  ({DateTime start, DateTime end})? get _selection {
    final first = _selected;
    if (first == null) return null;
    final last = _rangeEnd ?? first;
    return last.isBefore(first)
        ? (start: last, end: first.add(const Duration(minutes: 1)))
        : (start: first, end: last.add(const Duration(minutes: 1)));
  }

  bool _isSelected(DateTime at) {
    final selection = _selection;
    return selection != null && !at.isBefore(selection.start) && at.isBefore(selection.end);
  }

  List<Map<String, dynamic>> _observations(Map<String, dynamic> minute) => _rows(minute['observations']);

  String _laneOf(Map<String, dynamic> event) {
    final kind = event['kind'];
    return kind is String && _knownLanes.contains(kind) ? kind : _otherLane;
  }

  String _laneLabel(String lane) => lane == _otherLane ? context.l10n.categoryOther : lane;

  void _openChat() {
    final selection = _selection;
    if (selection == null || _offline) return;
    openChatSheet(
      context,
      ChatPage(
        isPivotBottom: false,
        initialChatContext: ChatPageContext(
          type: 'timeline',
          startDate: selection.start.toUtc().toIso8601String(),
          endDate: selection.end.toUtc().toIso8601String(),
          title: '${MaterialLocalizations.of(context).formatShortDate(selection.start.toLocal())} '
              '${_time(selection.start)}–${_time(selection.end)}',
        ),
      ),
    );
  }

  Widget _timeline(BuildContext context, Set<String> lanes) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final width = _minuteWidths[_zoom];
    final stamps = _minutes.map((row) => DateTime.parse(row['minute'] as String)).toList();
    final laneCounts = _minutes.map((minute) {
      final counts = <String, int>{};
      for (final event in _observations(minute)) {
        counts.update(_laneOf(event), (count) => count + 1, ifAbsent: () => 1);
      }
      return counts;
    }).toList();
    final reportStarts = _reports.map((report) => DateTime.parse(report['start'] as String)).toSet();
    final shownLanes = lanes.where((lane) => _lane == null || _lane == lane).toList();
    Widget label(String text) => SizedBox(
          height: 38,
          child:
              Align(alignment: Alignment.centerLeft, child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis)),
        );
    Widget cell(int index, {String? lane, bool report = false}) {
      final at = stamps[index];
      final selected = _isSelected(at);
      final count = lane == null ? 0 : laneCounts[index][lane] ?? 0;
      final marker = report && reportStarts.contains(at);
      final missing = _minutes[index]['status'] == 'missing';
      final text = lane == null && !report
          ? _time(at)
          : count > 0
              ? '$count'
              : '';
      final tooltip =
          lane != null ? '${_time(at)} · ${_laneLabel(lane)} · ${missing ? l10n.noActivityYet : count}' : _time(at);
      return SizedBox(
        width: width,
        height: 38,
        child: Tooltip(
          message: tooltip,
          child: InkWell(
            key: lane == null && !report ? ValueKey(at) : null,
            onTap: () => _select(at),
            onLongPress: () => _select(at, extend: true),
            child: Ink(
              decoration: BoxDecoration(
                color: selected
                    ? colors.primaryContainer
                    : count > 0
                        ? colors.secondaryContainer
                        : Colors.transparent,
                border: Border.all(color: colors.outlineVariant, width: 0.5),
              ),
              child: Center(
                child: missing && lane != null
                    ? Text('–', style: TextStyle(color: colors.outline))
                    : marker
                        ? Icon(Icons.description_outlined, size: 16, color: colors.primary)
                        : Text(text, style: Theme.of(context).textTheme.labelSmall, maxLines: 1),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        SizedBox(
          width: 90,
          child: Column(
            children: [
              label(l10n.date),
              for (final lane in shownLanes) label(_laneLabel(lane)),
              label(l10n.report),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            key: const Key('edge_timeline_grid'),
            controller: _horizontal,
            scrollDirection: Axis.horizontal,
            child: Column(
              children: [
                Row(children: [for (var i = 0; i < stamps.length; i++) cell(i)]),
                for (final lane in shownLanes)
                  Row(children: [for (var i = 0; i < stamps.length; i++) cell(i, lane: lane)]),
                Row(children: [for (var i = 0; i < stamps.length; i++) cell(i, report: true)]),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _details(BuildContext context) {
    final l10n = context.l10n;
    final selected = _selection;
    if (selected == null) return const SizedBox.shrink();
    final observations = [
      for (final minute in _minutes)
        if (_isSelected(DateTime.parse(minute['minute'] as String)))
          ..._observations(minute).where((event) => _lane == null || _laneOf(event) == _lane),
    ];
    final end = selected.end;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('${_time(selected.start)}–${_time(end)}'),
          trailing: TextButton.icon(
            key: const Key('edge_timeline_chat'),
            onPressed: _offline ? null : _openChat,
            icon: const Icon(Icons.chat_bubble_outline),
            label: Text(l10n.chat),
          ),
        ),
        if (observations.isEmpty) Text(l10n.noActivityYet),
        for (final event in observations.take(100))
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text('${event['label']}'),
            subtitle: Text([
              event['device'],
              if (_laneOf(event) == _otherLane) event['kind'],
              if (event['confidence'] case final num confidence) '${(confidence * 100).round()}%',
              event['detail'],
              event['ts'] is String ? _time(DateTime.parse(event['ts'] as String)) : null,
            ].whereType<String>().where((part) => part.isNotEmpty).join(' · ')),
          ),
      ],
    );
  }

  /// The edge report generator can emit degenerate output — summaries that
  /// are mostly punctuation/ellipsis with few real words. Showing it as text
  /// reads as corruption, not signal, so it's treated as unavailable.
  static bool _looksDegenerate(String text) {
    final trimmed = text.trim();
    if (trimmed.length < 8) return true;
    final wordChars = RegExp(r"[A-Za-zÀ-ÿ0-9'’]").allMatches(trimmed).length;
    return wordChars / trimmed.length < 0.5;
  }

  Widget _report(BuildContext context) {
    final l10n = context.l10n;
    final selected = _selected;
    final report = selected == null
        ? _reports.where((row) => row['status'] == 'completed').firstOrNull ?? _reports.firstOrNull
        : _reports.where((row) {
            final start = DateTime.parse(row['start'] as String);
            return !selected.isBefore(start) && selected.isBefore(start.add(const Duration(minutes: 10)));
          }).firstOrNull;
    final summary = report?['summary'];
    final status = report?['status'];
    final activities = (report?['activities'] as List?)?.whereType<String>() ?? const [];
    final uncertainty = (report?['uncertainty'] as List?)?.whereType<String>() ?? const [];
    final content = summary is String && summary.isNotEmpty && !_looksDegenerate(summary)
        ? summary
        : switch (status) {
            'pending' || 'running' => l10n.pending,
            'failed' => l10n.error,
            _ => l10n.noSummaryAvailable,
          };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              report == null ? l10n.report : '${l10n.report} · ${_time(DateTime.parse(report['start'] as String))}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            SelectableText(content, key: const Key('edge_timeline_report')),
            if (activities.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(l10n.activity, style: Theme.of(context).textTheme.labelLarge),
              for (final line in activities) Text(line),
            ],
            if (uncertainty.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(l10n.unknown, style: Theme.of(context).textTheme.labelLarge),
              for (final line in uncertainty) Text(line),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final material = MaterialLocalizations.of(context);
    final end = _end?.toLocal();
    final available = _minutes.expand(_observations).map(_laneOf).toSet();
    if (_lane != null) available.add(_lane!);
    final lanes = {..._knownLanes, _otherLane}.where(available.contains).toSet();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        key: const Key('edge_timeline_home'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, 4, 16, homeChatBarClearance(context)),
        children: [
          Row(
            children: [
              Expanded(child: Text(l10n.activity, style: Theme.of(context).textTheme.headlineSmall)),
              Text(_offline
                  ? l10n.offline
                  : _initial
                      ? l10n.loading
                      : l10n.connected),
              IconButton(
                key: const Key('edge_timeline_conversations'),
                tooltip: l10n.conversations,
                onPressed: widget.openConversations,
                icon: const Icon(Icons.forum_outlined),
              ),
            ],
          ),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                tooltip: material.previousPageTooltip,
                onPressed: _loading ? null : () => _showWindow((_end ?? _liveEnd()).subtract(_window)),
                icon: const Icon(Icons.chevron_left),
              ),
              TextButton.icon(
                onPressed: _loading ? null : _pickDate,
                icon: const Icon(Icons.calendar_today_outlined, size: 16),
                label: Text(end == null ? l10n.live : '${material.formatShortDate(end)} ${_time(end)}'),
              ),
              IconButton(
                tooltip: material.nextPageTooltip,
                onPressed: _loading || end == null
                    ? null
                    : () {
                        final next = end.add(_window);
                        unawaited(_showWindow(next.isBefore(_liveEnd()) ? next : null));
                      },
                icon: const Icon(Icons.chevron_right),
              ),
              if (end != null) TextButton(onPressed: _loading ? null : () => _showWindow(null), child: Text(l10n.live)),
              IconButton(
                tooltip: '${(_minuteWidths[(_zoom - 1).clamp(0, 2)] / 60 * 100).round()}%',
                onPressed: _zoom == 0 ? null : () => setState(() => _zoom--),
                icon: const Icon(Icons.zoom_out),
              ),
              IconButton(
                tooltip: '${(_minuteWidths[(_zoom + 1).clamp(0, 2)] / 60 * 100).round()}%',
                onPressed: _zoom == _minuteWidths.length - 1 ? null : () => setState(() => _zoom++),
                icon: const Icon(Icons.zoom_in),
              ),
            ],
          ),
          if (_loading && _minutes.isEmpty) const LinearProgressIndicator(),
          if (_offline) TextButton(onPressed: _loading ? null : _load, child: Text(l10n.retry)),
          if (_minutes.isNotEmpty) ...[
            if (lanes.length > 1)
              Wrap(
                spacing: 6,
                children: [
                  ChoiceChip(
                    label: Text(l10n.all),
                    selected: _lane == null,
                    onSelected: (_) => setState(() => _lane = null),
                  ),
                  for (final lane in lanes)
                    ChoiceChip(
                      label: Text(_laneLabel(lane)),
                      selected: _lane == lane,
                      onSelected: (_) => setState(() => _lane = lane),
                    ),
                ],
              ),
            _timeline(context, lanes),
            const SizedBox(height: 12),
            _report(context),
            _details(context),
          ] else if (!_loading && !_offline)
            Text(l10n.noActivityYet),
        ],
      ),
    );
  }
}
