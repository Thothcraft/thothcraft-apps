/// On-phone watch IMU calibration + prediction (thothcraft).
///
/// The phone windows the watch's live accel stream into 1s windows and
/// compares each window's features against per-label centroids learned
/// from user-collected calibration captures. Captures are labeled,
/// and persist under app docs so the
/// predictor survives restarts. This is phone-local — the brain relay is
/// a separate path in [WatchImuLink].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path_provider/path_provider.dart';

import 'package:omi/thoth/watch_link.dart';
import 'package:omi/utils/logger.dart';

/// One 1s IMU window (x/y/z accel in g).
class ImuWindow {
  ImuWindow({required this.started, required this.xs, required this.ys, required this.zs});
  final double started;
  final List<double> xs;
  final List<double> ys;
  final List<double> zs;

  int get samples => xs.length;

  Map<String, dynamic> toJson() => {
        'ts': started,
        'axes': {'x': xs, 'y': ys, 'z': zs},
      };

  factory ImuWindow.fromJson(Map<String, dynamic> j) {
    final axes = (j['axes'] as Map?) ?? const {};
    List<double> axis(String k) => ((axes[k] as List?) ?? const []).map((e) => (e as num).toDouble()).toList();
    return ImuWindow(
      started: (j['ts'] as num?)?.toDouble() ?? 0,
      xs: axis('x'),
      ys: axis('y'),
      zs: axis('z'),
    );
  }

  /// Gravity direction, motion along the three principal axes, and
  /// sample-to-sample motion. PCA is fitted to the centered XYZ window.
  List<double> features() {
    final n = samples;
    final mx = _mean(xs), my = _mean(ys), mz = _mean(zs);
    final gravity = math.max(math.sqrt(mx * mx + my * my + mz * mz), 0.01);
    var xx = 0.0, yy = 0.0, zz = 0.0, xy = 0.0, xz = 0.0, yz = 0.0, delta = 0.0;
    for (var i = 0; i < n; i++) {
      final x = xs[i] - mx, y = ys[i] - my, z = zs[i] - mz;
      xx += x * x;
      yy += y * y;
      zz += z * z;
      xy += x * y;
      xz += x * z;
      yz += y * z;
      if (i > 0) {
        final dx = xs[i] - xs[i - 1], dy = ys[i] - ys[i - 1], dz = zs[i] - zs[i - 1];
        delta += dx * dx + dy * dy + dz * dz;
      }
    }
    final eigen = _principalVariances(xx / n, yy / n, zz / n, xy / n, xz / n, yz / n);
    double logMotion(double variance) => variance < 1e-14 ? 0 : math.log(1 + math.sqrt(variance) / 0.002);
    return [mx / gravity, my / gravity, mz / gravity, ...eigen.map(logMotion), logMotion(delta / math.max(1, n - 1))];
  }

  static List<double> _principalVariances(double xx, double yy, double zz, double xy, double xz, double yz) {
    final mean = (xx + yy + zz) / 3;
    final a = xx - mean, b = yy - mean, c = zz - mean;
    final spread = math.sqrt((a * a + b * b + c * c + 2 * (xy * xy + xz * xz + yz * yz)) / 6);
    if (spread < 1e-12) return [mean, mean, mean];
    final determinant = a * b * c + 2 * xy * xz * yz - a * yz * yz - b * xz * xz - c * xy * xy;
    final ratio = (determinant / (2 * spread * spread * spread)).clamp(-1.0, 1.0);
    // Near repeated roots, roundoff at acos(±1) creates spurious motion.
    final angle = math.acos(1 - ratio.abs() < 1e-12 ? ratio.sign : ratio) / 3;
    final largest = mean + 2 * spread * math.cos(angle);
    final smallest = mean + 2 * spread * math.cos(angle + 2 * math.pi / 3);
    return [largest, 3 * mean - largest - smallest, smallest];
  }

  static double _mean(List<double> v) => v.reduce((a, b) => a + b) / v.length;

  /// Per-axis standard deviation (g).
  List<double> get axisStd => [for (final axis in [xs, ys, zs]) _std(axis)];

  static double _std(List<double> v) {
    final m = _mean(v);
    return math.sqrt(v.fold<double>(0, (t, x) => t + (x - m) * (x - m)) / v.length);
  }

  bool get usable =>
      samples >= 8 &&
      ys.length == samples &&
      zs.length == samples &&
      [xs, ys, zs].every((axis) => axis.every((value) => value.isFinite)) &&
      [xs, ys, zs].any((axis) => axis.any((value) => value != 0));
}

enum ImuDecision {
  needsCalibration('Capture at least two labels'),
  tooFar('Closest capture is outside the match limit'),
  ambiguous('The two best labels are too close'),
  settling('Waiting for consecutive matching windows'),
  accepted('Accepted'),
  recording('Recording calibration');

  const ImuDecision(this.description);
  final String description;
}

class ImuDetectionSettings {
  const ImuDetectionSettings({
    this.maxDistance = 2,
    this.minMargin = 0.35,
    this.consecutiveWindows = 3,
    this.orientationWeight = 1,
  });

  final double maxDistance;
  final double minMargin;
  final int consecutiveWindows;
  final double orientationWeight;

  factory ImuDetectionSettings.fromJson(Map<String, dynamic> json) {
    double field(String key, double fallback, double min, double max) {
      final value = json[key];
      return value is num && value.isFinite ? value.clamp(min, max).toDouble() : fallback;
    }

    return ImuDetectionSettings(
      maxDistance: field('maxDistance', 2, 0.5, 5),
      minMargin: field('minMargin', 0.35, 0, 1),
      consecutiveWindows: field('consecutiveWindows', 3, 1, 8).round(),
      orientationWeight: field('orientationWeight', 1, 0, 3),
    );
  }

  Map<String, num> toJson() => {
        'maxDistance': maxDistance,
        'minMargin': minMargin,
        'consecutiveWindows': consecutiveWindows,
        'orientationWeight': orientationWeight,
      };

  ImuDetectionSettings copyWith({
    double? maxDistance,
    double? minMargin,
    int? consecutiveWindows,
    double? orientationWeight,
  }) =>
      ImuDetectionSettings(
        maxDistance: maxDistance ?? this.maxDistance,
        minMargin: minMargin ?? this.minMargin,
        consecutiveWindows: consecutiveWindows ?? this.consecutiveWindows,
        orientationWeight: orientationWeight ?? this.orientationWeight,
      );

  ImuDecision evaluate(List<WatchPrediction> matches) {
    if (matches.length < 2) return ImuDecision.needsCalibration;
    if (matches.first.distance > maxDistance) return ImuDecision.tooFar;
    final margin = matches[1].distance - matches.first.distance;
    if (margin <= 0 || margin < minMargin) return ImuDecision.ambiguous;
    return ImuDecision.accepted;
  }
}

class ImuDiagnostics {
  const ImuDiagnostics({
    required this.window,
    required this.durationSeconds,
    required this.features,
    required this.matches,
    required this.decision,
    required this.consecutive,
    this.stillSeconds = 0,
  });

  final ImuWindow window;
  final double durationSeconds;
  final List<double> features;
  final List<WatchPrediction> matches;
  final ImuDecision decision;
  final int consecutive;

  /// Seconds of continuous off-wrist-like stillness (see [WatchCalibration.unwornAfter]).
  final double stillSeconds;
  bool get unworn => stillSeconds >= WatchCalibration.unwornAfter.inSeconds;

  double get sampleRate => (window.samples - 1) / durationSeconds;
  double? get margin => matches.length >= 2 ? matches[1].distance - matches[0].distance : null;
}

class _CaptureProfile {
  _CaptureProfile(List<ImuWindow> windows) {
    final features = windows.map((w) => w.features()).toList();
    for (var i = 0; i < features.first.length; i++) {
      final ordered = features.map((f) => f[i]).toList()..sort();
      final median = ordered[ordered.length ~/ 2];
      final deviations = ordered.map((value) => (value - median).abs()).toList()..sort();
      center.add(median);
      // Floors keep sensor noise and small pose changes from dominating distance.
      scale.add(math.max(i < 3 ? 0.12 : 0.55, 1.4826 * deviations[deviations.length ~/ 2]));
    }
  }

  final center = <double>[];
  final scale = <double>[];

  double distance(List<double> features, double orientationWeight) {
    var total = 0.0;
    for (var i = 0; i < features.length; i++) {
      final difference = (features[i] - center[i]) / scale[i];
      total += difference * difference * (i < 3 ? orientationWeight : 1);
    }
    return math.sqrt(total / (4 + 3 * orientationWeight));
  }
}

class WatchPrediction {
  WatchPrediction(this.label, this.distance);
  final String label;
  final double distance;

  @override
  String toString() => label;
}

/// Labeled capture + live predictor over the watch's IMU stream.
class WatchCalibration {
  WatchCalibration._();
  static final WatchCalibration instance = WatchCalibration._();

  /// Window length for capture + prediction.
  static const Duration windowLen = Duration(seconds: 1);
  static const int _minWindowSamples = 8;

  static const minCaptureWindows = 10;
  final _captures = <String, List<List<ImuWindow>>>{};
  final _profiles = <String, List<_CaptureProfile>>{};
  final _activeCapture = <ImuWindow>[];
  String? _candidate;
  int _consecutive = 0;
  ImuDetectionSettings _detectionSettings = const ImuDetectionSettings();
  ImuDetectionSettings get detectionSettings => _detectionSettings;
  ImuDiagnostics? latestDiagnostics;
  final _diagnosticsController = StreamController<ImuDiagnostics>.broadcast();
  Stream<ImuDiagnostics> get diagnosticsStream => _diagnosticsController.stream;
  final _recentDecisions = <ImuDecision>[];

  Map<ImuDecision, int> get recentDecisionCounts => {
        for (final decision in _recentDecisions.toSet())
          decision: _recentDecisions.where((value) => value == decision).length,
      };

  Future<void> updateDetectionSettings(ImuDetectionSettings settings) async {
    final previous = _detectionSettings;
    _detectionSettings = settings;
    _resetDecisionHistory();
    try {
      await persist();
    } catch (_) {
      if (identical(_detectionSettings, settings)) _detectionSettings = previous;
      rethrow;
    }
  }

  void _resetDecisionHistory() {
    _candidate = null;
    _consecutive = 0;
    _recentDecisions.clear();
  }

  Future<void>? _loading;
  Future<void> _writes = Future.value();
  String? captureStatus;
  double? _lastWindowAt;

  bool get hasRecentMotion {
    final last = _lastWindowAt;
    return last != null && DateTime.now().millisecondsSinceEpoch / 1000 - last < 4;
  }

  bool get hasCalibration => _profiles.values.where((profiles) => profiles.isNotEmpty).length >= 2;

  Map<String, int> get sessionCounts => {
        for (final entry in _captures.entries)
          entry.key: entry.value.fold<int>(0, (count, capture) => count + capture.length),
      };
  int captureCount(String label) => _captures[label]?.length ?? 0;

  // --- live stream wiring ---------------------------------------------------
  StreamSubscription<Map<String, double>>? _sampleSub;
  List<double> _wx = [], _wy = [], _wz = [];
  double? _wStart;
  bool _listening = false;

  final _predictionController = StreamController<WatchPrediction?>.broadcast();
  Stream<WatchPrediction?> get predictionStream => _predictionController.stream;

  /// Recording state.
  String? recordingLabel;
  DateTime? recordingUntil;
  int _recordedWindows = 0;
  int get recordedWindows => _recordedWindows;
  Timer? _recordTimer;
  final _recordProgressController = StreamController<int>.broadcast();
  Stream<int> get recordProgress => _recordProgressController.stream;

  /// Subscribe the watch's sample stream (idempotent). Called when the
  /// page mounts the card — safe while disconnected (stream stays open).
  void startListening() {
    if (_listening) return;
    _listening = true;
    _sampleSub = WatchImuLink.instance.sampleStream.listen(_onSample);
  }

  void stopListening() {
    _listening = false;
    _sampleSub?.cancel();
    _sampleSub = null;
    _clearWindow();
  }

  void _onSample(Map<String, double> s) {
    final timestamp = s['ts']!;
    if (_wStart != null && timestamp - _wStart! > 1.5) {
      _clearWindow();
      _resetDecisionHistory();
    }
    _wStart ??= timestamp;
    _wx.add(s['x']!);
    _wy.add(s['y']!);
    _wz.add(s['z']!);
    final elapsedMs = ((timestamp - _wStart!) * 1000).round();
    if (elapsedMs >= windowLen.inMilliseconds) _closeWindow(elapsedMs / 1000);
  }

  // --- wear detection -------------------------------------------------------
  // A worn wrist never holds a fixed orientation with sensor-floor motion for
  // minutes (pulse and posture corrections move it). Off-wrist = every window
  // for [unwornAfter] below [stillStdG] on all axes with the gravity direction
  // unchanged.
  static const unwornAfter = Duration(minutes: 2);
  static const stillStdG = 0.004;
  static const _stillTiltCos = 0.9995; // ~1.8°
  double _stillSeconds = 0;
  List<double>? _stillGravity;
  double? _lastStillAt;

  bool get unworn => _stillSeconds >= unwornAfter.inSeconds;

  void _trackWear(ImuWindow window, List<double> features) {
    final gravity = features.sublist(0, 3);
    final still = window.axisStd.every((v) => v < stillStdG);
    final anchor = _stillGravity;
    final sameTilt = anchor != null &&
        anchor[0] * gravity[0] + anchor[1] * gravity[1] + anchor[2] * gravity[2] >= _stillTiltCos;
    final last = _lastStillAt;
    if (!still || (anchor != null && !sameTilt) || (last != null && window.started - last > 5)) {
      _stillSeconds = 0;
      _stillGravity = still ? gravity : null;
    } else {
      _stillGravity ??= gravity;
      if (last != null) _stillSeconds += window.started - last;
    }
    _lastStillAt = still ? window.started : null;
  }

  void _clearWindow() {
    _wx = [];
    _wy = [];
    _wz = [];
    _wStart = null;
  }

  void _closeWindow(double durationSeconds) {
    if (_wx.length < _minWindowSamples) {
      _clearWindow();
      _resetDecisionHistory();
      return;
    }
    final window = ImuWindow(started: _wStart ?? 0, xs: _wx, ys: _wy, zs: _wz);
    _clearWindow();
    if (!window.usable) return;
    _lastWindowAt = window.started;
    final features = window.features();
    final matches = _rank(features);
    var decision = _detectionSettings.evaluate(matches);
    if (recordingLabel != null) {
      _activeCapture.add(window);
      _recordedWindows++;
      _recordProgressController.add(_recordedWindows);
      decision = ImuDecision.recording;
    } else {
      final candidate = decision == ImuDecision.accepted ? matches.first.label : null;
      _consecutive = candidate == null
          ? 0
          : candidate == _candidate
              ? _consecutive + 1
              : 1;
      _candidate = candidate;
      if (candidate != null && _consecutive < _detectionSettings.consecutiveWindows) {
        decision = ImuDecision.settling;
      }
      _predictionController.add(decision == ImuDecision.accepted ? matches.first : null);
    }
    if (decision != ImuDecision.recording) {
      _recentDecisions.add(decision);
      if (_recentDecisions.length > 30) _recentDecisions.removeAt(0);
    }
    _trackWear(window, features);
    final diagnostics = ImuDiagnostics(
      window: window,
      durationSeconds: durationSeconds,
      features: features,
      matches: matches,
      decision: decision,
      consecutive: _consecutive,
      stillSeconds: _stillSeconds,
    );
    latestDiagnostics = diagnostics;
    _diagnosticsController.add(diagnostics);
  }

  // --- capture ---------------------------------------------------------------

  /// Record labeled windows for [duration]. Completes/saves when the timer fires or via
  /// [stopRecording].
  void startRecording(String label, {Duration duration = const Duration(minutes: 1)}) {
    label = label.trim().toLowerCase();
    if (label.isEmpty) throw ArgumentError('label required');
    startListening();
    if (recordingLabel != null) throw StateError('Finish the current capture first');
    captureStatus = null;
    _activeCapture.clear();
    _resetDecisionHistory();
    _clearWindow();
    recordingLabel = label;
    _recordedWindows = 0;
    recordingUntil = DateTime.now().add(duration);
    _recordTimer?.cancel();
    _recordTimer = Timer(duration, () => stopRecording());
  }

  /// End the capture; persist the labeled windows.
  Future<void> stopRecording({bool save = true}) async {
    _recordTimer?.cancel();
    _recordTimer = null;
    final label = recordingLabel;
    recordingLabel = null;
    recordingUntil = null;
    if (label == null) return;
    final capture = List<ImuWindow>.of(_activeCapture);
    _activeCapture.clear();
    _resetDecisionHistory();
    if (save && capture.length >= minCaptureWindows) {
      _captures.putIfAbsent(label, () => []).add(capture);
      _profiles.putIfAbsent(label, () => []).add(_CaptureProfile(capture));
      captureStatus = 'Saved $label · ${capture.length} windows';
      try {
        await persist();
      } catch (e) {
        captureStatus = 'Could not save the capture. Keep the app open and try again.';
        Logger.debug('watch calibration persist failed: $e');
      }
    } else if (save) {
      captureStatus = 'Too few IMU windows to save. Check the watch connection and retry.';
    }
    _recordProgressController.add(_recordedWindows);
  }

  Future<void> deleteLabel(String label) async {
    _captures.remove(label);
    _profiles.remove(label);
    _resetDecisionHistory();
    await persist();
  }

  // --- persistence -----------------------------------------------------------

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/watch_calibration.json');
  }

  Future<void> persist() {
    final json = jsonEncode({
      'version': 2,
      'detectionSettings': _detectionSettings.toJson(),
      'captures': _captures.map((label, captures) => MapEntry(
            label,
            captures.map((windows) => windows.map((w) => w.toJson()).toList()).toList(),
          )),
    });
    final write = _writes.then((_) async {
      final file = await _file();
      final pending = File('${file.path}.tmp');
      await pending.writeAsString(json, flush: true);
      await pending.rename(file.path);
    });
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return write;
  }

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return;
      final doc = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final storedSettings = doc['detectionSettings'];
      if (storedSettings is Map<String, dynamic>) {
        _detectionSettings = ImuDetectionSettings.fromJson(storedSettings);
      }
      final stored = (doc['captures'] ?? doc['sessions']) as Map<String, dynamic>? ?? {};
      final legacy = doc['captures'] == null;
      for (final entry in stored.entries) {
        if (entry.value is! List) continue;
        final groups = legacy ? [entry.value] : entry.value as List;
        final captures = <List<ImuWindow>>[];
        for (final group in groups.whereType<List>()) {
          final windows = group
              .whereType<Map>()
              .map(
                (window) => ImuWindow.fromJson(Map<String, dynamic>.from(window)),
              )
              .where((window) => window.usable)
              .toList();
          if (windows.isNotEmpty) captures.add(windows);
        }
        if (captures.isEmpty) continue;
        _captures[entry.key] = captures;
        _profiles[entry.key] = captures.where((c) => c.length >= minCaptureWindows).map(_CaptureProfile.new).toList();
      }
    } catch (e) {
      Logger.debug('watch calibration load failed: $e');
    }
  }

  List<WatchPrediction> _rank(List<double> features) {
    final matches = <WatchPrediction>[];
    for (final entry in _profiles.entries) {
      if (entry.value.isEmpty) continue;
      final nearest = entry.value
          .map((profile) => profile.distance(features, _detectionSettings.orientationWeight))
          .reduce(math.min);
      matches.add(WatchPrediction(entry.key, nearest));
    }
    return matches..sort((a, b) => a.distance.compareTo(b.distance));
  }

  WatchPrediction? predict(ImuWindow window) {
    if (!window.usable) return null;
    final matches = _rank(window.features());
    return _detectionSettings.evaluate(matches) == ImuDecision.accepted ? matches.first : null;
  }
}
