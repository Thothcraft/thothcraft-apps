/// Watch device screen — wrist IMU activity recognition.
///
/// - Link status from Room1's central link (InfiniTime/thothWatch).
/// - Calibration for the three core postures: stand / sit / sleep
///   (subset activity session on the node, then optional full walk/run).
/// - Live activity + posture prediction incl. the fused watch+necklace
///   result when both stream IMU windows.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/thoth/pages/calibration_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

class WatchPage extends StatefulWidget {
  const WatchPage({super.key});

  @override
  State<WatchPage> createState() => _WatchPageState();
}

class _WatchPageState extends State<WatchPage> {
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<RoomProvider>().refreshFleet();
      context.read<RoomProvider>().startPolling();
    });
  }

  @override
  void dispose() {
    context.read<RoomProvider>().stopPolling();
    super.dispose();
  }

  Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : const {};

  Map<String, dynamic>? _link(RoomProvider room) {
    final links = room.bleDevices['links'];
    if (links is! List) return null;
    for (final l in links) {
      if (l is Map && l['kind'] == 'watch') return _map(l);
    }
    return null;
  }

  Map<String, dynamic>? _activityFor(RoomProvider room, String subject) {
    final latest = room.taskModels['latest'];
    if (latest is! Map) return null;
    final v = latest['activity:$subject'];
    return v is Map ? _map(v) : null;
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    final link = _link(room);
    final cal = room.calibrationStatus;
    final sessionActive = cal['active'] == true && cal['kind'] == 'activity';
    final fused = _activityFor(room, 'fused');
    final subjects = <String>{
      for (final k in _map(room.taskModels['latest']).keys)
        if (k.startsWith('activity:')) k.substring(9),
    }..remove('fused');

    return Scaffold(
      appBar: AppBar(title: const Text('Watch')),
      body: !room.isConfigured
          ? const Center(child: Text('Set up Room1 first'))
          : ListView(
              padding: const EdgeInsets.all(OmiSpacing.md),
              children: [
                _statusCard(link),
                const SizedBox(height: OmiSpacing.md),
                _calibrateCard(room, sessionActive, cal),
                const SizedBox(height: OmiSpacing.md),
                _activityCard(fused, subjects, room),
                if (_error != null) ...[
                  const SizedBox(height: OmiSpacing.sm),
                  Text(_error!, style: OmiType.caption.copyWith(color: OmiColors.danger)),
                ],
              ],
            ),
    );
  }

  Widget _statusCard(Map<String, dynamic>? link) {
    final st = _map(link?['last_status']);
    final info = _map(link?['info']);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.circle,
                size: 10, color: link?['connected'] == true ? OmiColors.success : OmiColors.textSecondary),
            const SizedBox(width: OmiSpacing.sm),
            Expanded(
              child: Text(
                link?['connected'] == true ? 'Linked through Room1' : 'Not linked to Room1',
                style: OmiType.title3,
              ),
            ),
          ]),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            'fw ${info['firmware'] ?? '—'}   battery ${st['battery_pct'] ?? '—'}%   '
            'hr ${st['heart_rate'] ?? '—'} bpm',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
          if (link?['connected'] != true)
            Padding(
              padding: const EdgeInsets.only(top: OmiSpacing.xs),
              child: Text(
                'Enroll the watch on Room1 (BLE) — it streams IMU windows the '
                'activity model learns from.',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _calibrateCard(RoomProvider room, bool sessionActive, Map<String, dynamic> cal) {
    final steps = (cal['steps'] as List?) ?? const [];
    final current = cal['current'];
    final counts = _map(cal['counts']);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Activity recognition (stand · sit · sleep)', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            'Teach the watch+necklace IMU what each posture looks like. '
            'The node refines its rules and trains a small classifier.',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.md),
          if (!sessionActive)
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                icon: const Icon(Icons.play_arrow),
                label: const Text('Calibrate stand / sit / sleep'),
                onPressed: _busy ? null : () => _run(() => room.client.calibrationStart(
                    'activity', steps: const ['standing', 'sitting', 'lying'])),
              ),
              OutlinedButton(
                onPressed: _busy ? null : () => routeToPage(context, const CalibrationPage()),
                child: const Text('Full calibration'),
              ),
            ])
          else ...[
            Text('Session running — move through:', style: OmiType.caption),
            const SizedBox(height: OmiSpacing.sm),
            for (final s in steps)
              if (s is Map)
                Padding(
                  padding: const EdgeInsets.only(bottom: OmiSpacing.sm),
                  child: Row(children: [
                    Icon(
                      current == s['label'] ? Icons.play_circle : Icons.circle_outlined,
                      size: 18,
                      color: current == s['label'] ? OmiColors.success : OmiColors.textSecondary,
                    ),
                    const SizedBox(width: OmiSpacing.sm),
                    Expanded(child: Text('${s['label']}  (~${s['duration_s']}s)')),
                    Text('${counts[s['label']] ?? 0}', style: OmiType.caption),
                    const SizedBox(width: OmiSpacing.sm),
                    if (current != s['label'])
                      TextButton(
                        onPressed: _busy ? null : () => _run(() => room.client
                            .calibrationStep('${s['label']}', 'start')),
                        child: const Text('start'),
                      )
                    else
                      TextButton(
                        onPressed: _busy ? null : () => _run(() => room.client
                            .calibrationStep('${s['label']}', 'stop')),
                        child: const Text('stop'),
                      ),
                  ]),
                ),
            const SizedBox(height: OmiSpacing.sm),
            FilledButton(
              onPressed: _busy ? null : () => _run(room.client.calibrationFinish),
              child: const Text('Finish & train'),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _activityCard(Map<String, dynamic>? fused, Set<String> subjects, RoomProvider room) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Live activity', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.sm),
          if (fused != null)
            _predRow('watch + necklace', fused)
          else
            Text('Fused prediction appears when both watch and necklace stream.',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
          for (final s in subjects) _predRow(s, _activityFor(room, s)),
          if (subjects.isEmpty && fused == null)
            Padding(
              padding: const EdgeInsets.only(top: OmiSpacing.sm),
              child: Text('No IMU windows yet — wear the watch to stream motion.',
                  style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
            ),
        ]),
      ),
    );
  }

  Widget _predRow(String subject, Map<String, dynamic>? pred) {
    if (pred == null) return const SizedBox.shrink();
    final conf = ((pred['confidence'] as num?) ?? 0) * 100;
    final meta = _map(pred['meta']);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        SizedBox(width: 120, child: Text(subject, style: OmiType.caption)),
        Expanded(child: Text('${pred['label'] ?? '—'}', style: OmiType.body)),
        Text(
          '${meta['posture'] ?? ''}  ${conf.toStringAsFixed(0)}%',
          style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
        ),
      ]),
    );
  }

  Future<void> _run(Future<Map<String, dynamic>> Function() fn) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await fn();
      if (mounted) await context.read<RoomProvider>().refresh();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}
