/// Phone-side physical activity → Edge timeline (`kind: activity`).
///
/// The phone classifies the watch IMU stream ([WatchCalibration]); this relay
/// posts the decision on every label change plus a heartbeat so the timeline
/// Activity lane is continuous. Each event's `detail` carries the same
/// statistics as the Advanced IMU page, so tapping a timeline point explains
/// the prediction.
library;

import 'dart:async';
import 'dart:convert';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/thoth/watch_calibration.dart';

class WatchActivityRelay {
  WatchActivityRelay({Future<bool> Function(Map<String, dynamic> event)? post}) : _post = post ?? _postToEdge;
  static final WatchActivityRelay instance = WatchActivityRelay();

  static const heartbeat = Duration(seconds: 60);
  final Future<bool> Function(Map<String, dynamic> event) _post;
  StreamSubscription<ImuDiagnostics>? _sub;
  String? _lastLabel;
  DateTime? _lastSent;
  bool _sending = false;

  void start() {
    if (_sub != null) return;
    final calibration = WatchCalibration.instance;
    unawaited(calibration.load());
    calibration.startListening();
    _sub = calibration.diagnosticsStream.listen((d) => unawaited(handle(d, calibration.detectionSettings)));
  }

  /// Label shown on the timeline for one decision window, or null while the
  /// classifier has nothing to report (recording, settling, no calibration).
  static String? labelFor(ImuDiagnostics d) {
    if (d.decision == ImuDecision.recording) return null;
    if (d.unworn || (d.decision == ImuDecision.accepted && d.matches.first.label.toLowerCase() == 'unworn')) {
      return 'Not worn';
    }
    return switch (d.decision) {
      ImuDecision.accepted => _title(d.matches.first.label),
      ImuDecision.tooFar || ImuDecision.ambiguous => 'Unrecognized movement',
      _ => null,
    };
  }

  static String _title(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  static Map<String, dynamic> eventFor(ImuDiagnostics d, ImuDetectionSettings settings, String label, DateTime now) {
    final w = d.window;
    final f = d.features;
    double r(double v, [int digits = 4]) => double.parse(v.toStringAsFixed(digits));
    double mean(List<double> v) => v.isEmpty ? 0 : v.reduce((a, b) => a + b) / v.length;
    final g = w.features().take(3).toList();
    final std = w.axisStd;
    return {
      'id': 'watch-activity-${now.microsecondsSinceEpoch}',
      'ts': now.toUtc().toIso8601String(),
      'kind': 'activity',
      'device': 'Watch',
      'label': label,
      'source_id': 'phone-imu',
      if (!d.unworn && d.matches.isNotEmpty && d.decision == ImuDecision.accepted)
        'confidence': r((1 - d.matches.first.distance / settings.maxDistance).clamp(0, 1).toDouble(), 3),
      'detail': jsonEncode({
        'decision': d.unworn ? 'not worn' : d.decision.description,
        'model': 'phone-imu-robust-v1',
        if (d.matches.isNotEmpty) 'distance': r(d.matches.first.distance, 3),
        'max_distance': settings.maxDistance,
        if (d.margin case final m?) 'label_gap': r(m, 3),
        'min_label_gap': settings.minMargin,
        'consecutive': '${d.consecutive}/${settings.consecutiveWindows}',
        'samples': w.samples,
        'sample_rate_hz': r(d.sampleRate, 1),
        'window_s': r(d.durationSeconds, 2),
        'still_s': r(d.stillSeconds, 0),
        'gravity': {'x': r(mean(w.xs), 3), 'y': r(mean(w.ys), 3), 'z': r(mean(w.zs), 3)},
        'gravity_dir': {'x': r(g[0], 3), 'y': r(g[1], 3), 'z': r(g[2], 3)},
        'axis_std_g': {'x': r(std[0]), 'y': r(std[1]), 'z': r(std[2])},
        if (f.isNotEmpty) 'motion_summary': [for (final c in f) r(c, 3)],
        'matches': {for (final m in d.matches.take(4)) m.label: r(m.distance, 3)},
      }),
    };
  }

  Future<void> handle(ImuDiagnostics d, ImuDetectionSettings settings, {DateTime? now}) async {
    final label = labelFor(d);
    if (label == null || _sending) return;
    final at = now ?? DateTime.now();
    final last = _lastSent;
    if (label == _lastLabel && last != null && at.difference(last) < heartbeat) return;
    _sending = true;
    try {
      if (await _post(eventFor(d, settings, label, at))) {
        _lastLabel = label;
        _lastSent = at;
      }
    } catch (_) {
    } finally {
      _sending = false;
    }
  }

  static Future<bool> _postToEdge(Map<String, dynamic> event) async {
    final base = (Env.apiBaseUrl ?? '').replaceFirst(RegExp(r'/$'), '');
    if (base.isEmpty) return false;
    final response = await makeApiCall(
      url: '$base/v1/local/timeline/observations',
      headers: const {'Content-Type': 'application/json'},
      method: 'POST',
      body: jsonEncode({
        'observations': [event]
      }),
      signOutOn401: false,
    );
    return response != null && response.statusCode ~/ 100 == 2;
  }
}
