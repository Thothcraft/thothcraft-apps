import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:omi/thoth/watch_calibration.dart';

class WatchImuDiagnosticsPage extends StatefulWidget {
  const WatchImuDiagnosticsPage({super.key});

  @override
  State<WatchImuDiagnosticsPage> createState() => _WatchImuDiagnosticsPageState();
}

class _WatchImuDiagnosticsPageState extends State<WatchImuDiagnosticsPage> {
  final _calibration = WatchCalibration.instance;
  late ImuDetectionSettings _draft = _calibration.detectionSettings;
  StreamSubscription<ImuDiagnostics>? _subscription;
  Timer? _clock;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _subscription = _calibration.diagnosticsStream.listen((_) {
      if (mounted) setState(() {});
    });
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && !_calibration.hasRecentMotion) setState(() {});
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _clock?.cancel();
    super.dispose();
  }

  Future<void> _apply() async {
    setState(() => _saving = true);
    try {
      await _calibration.updateDetectionSettings(_draft);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('IMU settings saved')));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not save settings')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _calibration.latestDiagnostics;
    final active = _calibration.detectionSettings;
    final changed = _draft.toJson().entries.any((entry) => entry.value != active.toJson()[entry.key]);
    return Scaffold(
      appBar: AppBar(title: const Text('Advanced IMU')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Live decision', style: Theme.of(context).textTheme.titleLarge),
          if (snapshot == null)
            const Text('Connect to the watch to see IMU samples.')
          else ...[
            if (!_calibration.hasRecentMotion) const Text('No recent IMU data. Showing the last complete window.'),
            _decision(snapshot, active),
            const SizedBox(height: 12),
            _raw(snapshot),
            _features(snapshot),
          ],
          const SizedBox(height: 20),
          Text('Detection sensitivity', style: Theme.of(context).textTheme.titleLarge),
          _slider(
            'Maximum match distance',
            'Higher accepts windows farther from their closest saved capture.',
            _draft.maxDistance,
            0.5,
            5,
            45,
            1,
            (value) => _draft.copyWith(maxDistance: value),
          ),
          _slider(
            'Minimum label gap',
            'Higher requires a larger lead over the second-closest label.',
            _draft.minMargin,
            0,
            1,
            20,
            2,
            (value) => _draft.copyWith(minMargin: value),
          ),
          _slider(
            'Consecutive windows',
            'Higher reduces label flicker and takes longer to settle.',
            _draft.consecutiveWindows.toDouble(),
            1,
            8,
            7,
            0,
            (value) => _draft.copyWith(consecutiveWindows: value.round()),
          ),
          _slider(
            'Orientation weight',
            'Higher emphasizes gravity direction. Zero compares only motion.',
            _draft.orientationWeight,
            0,
            3,
            30,
            1,
            (value) => _draft.copyWith(orientationWeight: value),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(onPressed: changed && !_saving ? _apply : null, child: const Text('Apply settings')),
              TextButton(
                onPressed: _saving ? null : () => setState(() => _draft = const ImuDetectionSettings()),
                child: const Text('Reset to defaults'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _decision(ImuDiagnostics snapshot, ImuDetectionSettings active) {
    final counts = _calibration.recentDecisionCounts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          snapshot.decision == ImuDecision.accepted
              ? 'Accepted: ${snapshot.matches.first.label}'
              : snapshot.decision.description,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        Text('${snapshot.window.samples} XYZ samples · ${snapshot.sampleRate.toStringAsFixed(1)} Hz'
            ' · ${snapshot.durationSeconds.toStringAsFixed(2)} s'),
        if (snapshot.matches.isNotEmpty)
          Text('Closest capture distance: ${snapshot.matches.first.distance.toStringAsFixed(2)}'
              ' / ${active.maxDistance.toStringAsFixed(2)} maximum'),
        if (snapshot.margin case final margin?)
          Text('Label gap: ${margin.toStringAsFixed(2)} / ${active.minMargin.toStringAsFixed(2)} minimum'),
        Text('Consecutive matches: ${snapshot.consecutive} / ${active.consecutiveWindows} required'),
        Text(snapshot.unworn
            ? 'Wear: not worn (still ${snapshot.stillSeconds.round()} s)'
            : 'Wear: worn · still ${snapshot.stillSeconds.round()} s'
                ' / ${WatchCalibration.unwornAfter.inSeconds} s off-wrist limit'),
        for (final match in snapshot.matches) Text('${match.label}: ${match.distance.toStringAsFixed(3)}'),
        if (counts.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('Last ${counts.values.reduce((a, b) => a + b)} decisions'),
            children: [
              for (final decision in ImuDecision.values)
                if (counts[decision] case final count?)
                  ListTile(dense: true, title: Text(decision.description), trailing: Text('$count')),
            ],
          ),
      ],
    );
  }

  Widget _raw(ImuDiagnostics snapshot) {
    final window = snapshot.window;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('Raw XYZ samples (g)'),
      children: [
        const Wrap(
          spacing: 16,
          children: [
            Text('X', style: TextStyle(color: Colors.red)),
            Text('Y', style: TextStyle(color: Colors.green)),
            Text('Z', style: TextStyle(color: Colors.blue)),
          ],
        ),
        SizedBox(height: 130, width: double.infinity, child: CustomPaint(painter: _AxesPlot(window))),
        const Text('All three axes share the same vertical scale.'),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            columnSpacing: 18,
            dataRowMinHeight: 28,
            dataRowMaxHeight: 32,
            columns: const [
              DataColumn(label: Text('Sample')),
              DataColumn(label: Text('X'), numeric: true),
              DataColumn(label: Text('Y'), numeric: true),
              DataColumn(label: Text('Z'), numeric: true),
            ],
            rows: [
              for (var i = 0; i < window.samples; i++)
                DataRow(cells: [
                  DataCell(Text('${i + 1}')),
                  for (final value in [window.xs[i], window.ys[i], window.zs[i]])
                    DataCell(Text(value.toStringAsFixed(4))),
                ]),
            ],
          ),
        ),
      ],
    );
  }

  Widget _features(ImuDiagnostics snapshot) {
    final f = snapshot.features;
    String values(Iterable<double> items) => items.map((value) => value.toStringAsFixed(3)).join(' / ');
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('Processed features'),
      children: [
        ListTile(dense: true, title: const Text('Gravity direction (X / Y / Z)'), subtitle: Text(values(f.take(3)))),
        ListTile(
            dense: true, title: const Text('PCA motion (PC1 / PC2 / PC3)'), subtitle: Text(values(f.skip(3).take(3)))),
        ListTile(dense: true, title: const Text('Sample-to-sample motion'), subtitle: Text(f[6].toStringAsFixed(3))),
        const ListTile(
          dense: true,
          title: Text('Motion features use log(1 + motion in g / 0.002).'),
          subtitle: Text('PCA motion is the square root of each centered covariance eigenvalue before the log.'),
        ),
      ],
    );
  }

  Widget _slider(
    String label,
    String help,
    double value,
    double min,
    double max,
    int divisions,
    int decimals,
    ImuDetectionSettings Function(double) update,
  ) {
    final formatted = value.toStringAsFixed(decimals);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text('$label · $formatted'),
        Slider(
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          label: formatted,
          semanticFormatterCallback: (value) => '$label ${value.toStringAsFixed(decimals)}',
          onChanged: _saving ? null : (value) => setState(() => _draft = update(value)),
        ),
        Text(help, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

class _AxesPlot extends CustomPainter {
  const _AxesPlot(this.window);
  final ImuWindow window;

  @override
  void paint(Canvas canvas, Size size) {
    final axes = [window.xs, window.ys, window.zs];
    final samples = axes.expand((axis) => axis);
    final min = samples.reduce(math.min);
    final range = math.max(samples.reduce(math.max) - min, 0.01);
    const colors = [Colors.red, Colors.green, Colors.blue];

    for (var axis = 0; axis < axes.length; axis++) {
      final values = axes[axis];
      final path = Path();
      for (var i = 0; i < values.length; i++) {
        final x = size.width * i / (values.length - 1);
        final y = size.height - 4 - (size.height - 8) * (values[i] - min) / range;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
          path,
          Paint()
            ..color = colors[axis]
            ..strokeWidth = 2
            ..style = PaintingStyle.stroke);
    }
  }

  @override
  bool shouldRepaint(_AxesPlot oldDelegate) => oldDelegate.window != window;
}
