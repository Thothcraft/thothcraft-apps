/// One timeline of physical + digital activity across every device.
///
/// Physical: Room1's predictions — presence, zone (named via the room
/// layout), and posture/activity from the watch/necklace IMU (stand / sit /
/// sleep / walk). Digital: events devices post to Brain `/v1/activity`
/// (desktop app focus, phone sessions, recordings).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/thoth/fleet.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';

enum TimelineFilter { all, physical, digital }

Color _kindColor(String kind) => kind == 'physical' ? OmiColors.success : OmiColors.accent;

class TimelineEvent {
  TimelineEvent({required this.ts, required this.device, required this.kind, required this.label, this.detail});

  final DateTime ts;
  final String device;
  final String kind;
  final String label;
  final String? detail;
}

/// Post digital activity from this phone (best-effort, never throws).
Future<void> logPhoneActivity(String label, {String? detail}) async {
  try {
    await makeApiCall(
      url: '${Env.apiBaseUrl}v1/activity',
      headers: const {},
      method: 'POST',
      body: jsonEncode({
        'device': 'phone',
        'kind': 'digital',
        'label': label,
        if (detail != null) 'detail': detail,
        'ts': DateTime.now().toUtc().toIso8601String(),
      }),
      signOutOn401: false,
    );
  } catch (_) {}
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
    if (task.isEmpty || label.isEmpty || label == 'unknown' || ts is! num) continue;
    if (last[task] == label) continue;
    last[task] = label;
    String device = 'room1';
    switch (task) {
      case 'zone':
        label = 'In ${zoneNames[label] ?? label}';
      case 'presence':
        label = label == 'occupied' ? 'Entered the room' : 'Room empty';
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
  const ActivityTimelinePage({super.key});

  @override
  State<ActivityTimelinePage> createState() => _ActivityTimelinePageState();
}

class _ActivityTimelinePageState extends State<ActivityTimelinePage> {
  TimelineFilter _filter = TimelineFilter.all;
  List<TimelineEvent> _events = const [];
  bool _loading = true;
  String? _note;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final room = context.read<RoomProvider>();
    final events = <TimelineEvent>[];
    final notes = <String>[];
    if (room.isConfigured) {
      try {
        final zoneNames = <String, String>{};
        try {
          final doc = await room.client.room();
          for (final z in (doc['zones'] as List? ?? const [])) {
            if (z is Map) zoneNames['${z['id']}'] = '${z['name']}';
          }
        } catch (_) {}
        events.addAll(roomPredictionEvents(await room.client.predictions(limit: 500), zoneNames));
      } catch (_) {
        notes.add('Room1 not reachable — physical activity from it is hidden.');
      }
    } else {
      notes.add('Set up Room1 to add presence, zones and posture.');
    }
    try {
      final resp = await makeApiCall(
          url: '${Env.apiBaseUrl}v1/activity?limit=300', headers: const {}, method: 'GET', body: '', signOutOn401: false);
      if (resp != null && resp.statusCode == 200) {
        final rows = (jsonDecode(resp.body) as Map)['events'] as List? ?? const [];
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
      }
    } catch (_) {
      notes.add('Digital activity unavailable offline.');
    }
    events.sort((a, b) => b.ts.compareTo(a.ts));
    if (!mounted) return;
    setState(() {
      _events = events;
      _loading = false;
      _note = notes.isEmpty ? null : notes.join(' ');
    });
  }

  @override
  Widget build(BuildContext context) {
    final shown = _events
        .where((e) => _filter == TimelineFilter.all || e.kind == _filter.name)
        .toList(growable: false);
    return Scaffold(
      appBar: AppBar(title: const Text('Activity timeline')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(OmiSpacing.md),
          children: [
            SegmentedButton<TimelineFilter>(
              segments: const [
                ButtonSegment(value: TimelineFilter.all, label: Text('All')),
                ButtonSegment(value: TimelineFilter.physical, label: Text('Physical')),
                ButtonSegment(value: TimelineFilter.digital, label: Text('Digital')),
              ],
              selected: {_filter},
              onSelectionChanged: (s) => setState(() => _filter = s.first),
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
      Container(
          width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
      const SizedBox(width: 6),
      Text(label, style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
    ]);
  }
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
