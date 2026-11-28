/// Guided calibration wizard for Room1's task models.
///
/// Two sessions, matching `task_models.ROOM_STEPS` / `ACTIVITY_STEPS`:
/// - room: EMPTY (background + per-sector SNR thresholds) then a 30 s
///   walk-through in each of the six zones → near/far range threshold +
///   optional zone classifier.
/// - activity: labelled IMU poses (lying/sitting/standing/walking/...) →
///   posture upright reference + optional activity GBM.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';

class CalibrationPage extends StatefulWidget {
  const CalibrationPage({super.key});

  @override
  State<CalibrationPage> createState() => _CalibrationPageState();
}

class _CalibrationPageState extends State<CalibrationPage> {
  Map<String, dynamic>? _report;
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<Map<String, dynamic>> Function() fn) async {
    final room = context.read<RoomProvider>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await fn();
      if (mounted) setState(() => _report = res['report'] is Map ? res['report'] as Map<String, dynamic> : _report);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await room.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    final status = room.calibrationStatus;
    final active = status['active'] == true;
    final steps = (status['steps'] as List?) ?? const [];
    final counts = (status['counts'] as Map?) ?? const {};
    final current = status['current'];

    return Scaffold(
      appBar: AppBar(title: const Text('Room calibration')),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.md),
        children: [
          if (!active) ...[
            Text('Room1 (this room)', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              'Calibrates this room1 unit against this room: leave the room '
              'empty ~1 min (background + presence thresholds), then stand in '
              'each of the 6 zones for 30 s. Repeat on the other unit if you '
              'add a second room.',
              style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
            ),
            const SizedBox(height: OmiSpacing.sm),
            FilledButton.icon(
              icon: const Icon(Icons.meeting_room),
              label: const Text('Room (zones + presence)'),
              onPressed: _busy ? null : () => _run(() => room.client.calibrationStart('room')),
            ),
            const SizedBox(height: OmiSpacing.lg),
            Text('Wearable IMU', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              'Hold each labelled pose while the chosen device streams. '
              'Separate sessions train that device alone; combined pools both '
              'for a model that works whichever you wear.',
              style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
            ),
            const SizedBox(height: OmiSpacing.sm),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.nightlight),
              label: const Text('Necklace only'),
              onPressed: _busy
                  ? null
                  : () => _run(() => room.client
                      .calibrationStart('activity', sources: const ['necklace', 'wrist'])),
            ),
            const SizedBox(height: OmiSpacing.sm),
            FilledButton.tonalIcon(
              key: const Key('calibrate_watch_posture'),
              icon: const Icon(Icons.watch),
              label: const Text('Watch only'),
              onPressed: _busy
                  ? null
                  : () => _run(() => room.client
                      .calibrationStart('activity', sources: const ['watch'])),
            ),
            const SizedBox(height: OmiSpacing.sm),
            OutlinedButton.icon(
              icon: const Icon(Icons.directions_walk),
              label: const Text('Combined (necklace + watch)'),
              onPressed: _busy ? null : () => _run(() => room.client.calibrationStart('activity')),
            ),
          ] else ...[
            Text(
              '${status['kind']} session'
              '${status['sources'] is List ? ' — ${(status['sources'] as List).join(' + ')}' : ''}',
              style: OmiType.title2,
            ),
            const SizedBox(height: OmiSpacing.sm),
            for (final step in steps)
              if (step is Map)
                _StepTile(
                  label: '${step['label']}',
                  duration: step['duration_s'],
                  optional: step['optional'] == true,
                  samples: counts[step['label']] as int? ?? 0,
                  isCurrent: current == step['label'],
                  busy: _busy,
                  onAction: (action) => _run(() => room.client.calibrationStep('${step['label']}', action)),
                ),
            const SizedBox(height: OmiSpacing.md),
            FilledButton(
              onPressed: _busy ? null : () => _run(() => room.client.calibrationFinish()),
              child: const Text('Finish & train'),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: OmiSpacing.md),
            Text(_error!, style: TextStyle(color: OmiColors.danger)),
          ],
          if (_report != null) ...[
            const SizedBox(height: OmiSpacing.lg),
            Text('Report', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.xs),
            ..._report!.entries.map((e) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('${e.key}: ${e.value}', style: OmiType.caption),
                )),
          ],
        ],
      ),
    );
  }
}

/// Human titles for the node's step ids (watch posture steps read as
/// Stand / Sit / Sleep; zones as "Left · near" etc.).
String _stepTitle(String id) {
  const named = {
    'standing': 'Stand — wear the watch, stand still',
    'sitting': 'Sit — sit as you usually do',
    'lying': 'Sleep — lie down as if sleeping',
    'walking': 'Walk around normally',
    'EMPTY': 'Empty room — step outside',
  };
  final hit = named[id];
  if (hit != null) return hit;
  final m = RegExp(r'^([LMR])_(NEAR|FAR)$').firstMatch(id);
  if (m == null) return id;
  final side = {'L': 'Left', 'M': 'Middle', 'R': 'Right'}[m.group(1)]!;
  return 'Stand in $side · ${m.group(2) == 'NEAR' ? 'near' : 'far'}';
}

class _StepTile extends StatelessWidget {
  const _StepTile({
    required this.label,
    required this.samples,
    required this.isCurrent,
    required this.busy,
    required this.onAction,
    this.duration,
    this.optional = false,
  });

  final String label;
  final dynamic duration;
  final bool optional;
  final int samples;
  final bool isCurrent;
  final bool busy;
  final void Function(String action) onAction;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        title: Text(_stepTitle(label)),
        subtitle: Text(
          '${duration != null ? '~${duration}s · ' : ''}$samples samples'
          '${optional ? ' · optional' : ''}',
          style: OmiType.caption,
        ),
        trailing: isCurrent
            ? FilledButton(
                onPressed: busy ? null : () => onAction('stop'),
                child: const Text('Stop'),
              )
            : Row(mainAxisSize: MainAxisSize.min, children: [
                if (samples > 0)
                  TextButton(onPressed: busy ? null : () => onAction('retake'), child: const Text('Retake')),
                OutlinedButton(onPressed: busy ? null : () => onAction('start'), child: const Text('Start')),
              ]),
      ),
    );
  }
}
