/// On-phone watch IMU calibration + prediction (thothcraft).
///
/// The phone windows the watch's live accel stream into 1s windows and
/// compares each window's features against per-label centroids learned
/// from user-collected calibration captures. Captures are labeled,
/// default 5 minutes (adjustable), and persist under app docs so the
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
    List<double> axis(String k) =>
        ((axes[k] as List?) ?? const []).map((e) => (e as num).toDouble()).toList();
    return ImuWindow(
      started: (j['ts'] as num?)?.toDouble() ?? 0,
      xs: axis('x'),
      ys: axis('y'),
      zs: axis('z'),
    );
  }

  /// Feature vector: per-axis mean, std, rms + magnitude mean/std.
  List<double> features() {
    final mags = <double>[];
    for (var i = 0; i < xs.length; i++) {
      mags.add(math.sqrt(xs[i] * xs[i] + ys[i] * ys[i] + zs[i] * zs[i]));
    }
    return [
      _mean(xs), _std(xs), _rms(xs),
      _mean(ys), _std(ys), _rms(ys),
      _mean(zs), _std(zs), _rms(zs),
      _mean(mags), _std(mags),
    ];
  }

  static double _mean(List<double> v) =>
      v.isEmpty ? 0 : v.reduce((a, b) => a + b) / v.length;

  static double _std(List<double> v) {
    if (v.length < 2) return 0;
    final m = _mean(v);
    return math.sqrt(v.fold<double>(0, (a, e) => a + (e - m) * (e - m)) / v.length);
  }

  static double _rms(List<double> v) =>
      v.isEmpty ? 0 : math.sqrt(v.fold<double>(0, (a, e) => a + e * e) / v.length);
}

class WatchPrediction {
  WatchPrediction({required this.label, required this.confidence, required this.distance});
  final String label;
  final double confidence; // 0..1
  final double distance;
  @override
  String toString() => '$label ${(confidence * 100).toStringAsFixed(0)}%';
}

/// Labeled capture + live predictor over the watch's IMU stream.
class WatchCalibration {
  WatchCalibration._();
  static final WatchCalibration instance = WatchCalibration._();

  /// Window length for capture + prediction.
  static const Duration windowLen = Duration(seconds: 1);
  static const int _minWindowSamples = 8;

  /// Sessions persisted: label -> windows.
  final Map<String, List<ImuWindow>> _sessions = {};
  Map<String, int> get sessionCounts => {for (final e in _sessions.entries) e.key: e.value.length};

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
    _wx = []; _wy = []; _wz = []; _wStart = null;
  }

  void _onSample(Map<String, double> s) {
    _wStart ??= s['ts'];
    _wx.add(s['x']!);
    _wy.add(s['y']!);
    _wz.add(s['z']!);
    final elapsedMs = ((s['ts']! - _wStart!) * 1000).round();
    if (elapsedMs >= windowLen.inMilliseconds) _closeWindow();
  }

  void _closeWindow() {
    if (_wx.length < _minWindowSamples) {
      _wx = []; _wy = []; _wz = []; _wStart = null;
      return;
    }
    final w = ImuWindow(started: _wStart ?? 0, xs: _wx, ys: _wy, zs: _wz);
    _wx = []; _wy = []; _wz = []; _wStart = null;
    if (recordingLabel != null) {
      _sessions.putIfAbsent(recordingLabel!, () => []).add(w);
      _recordedWindows++;
      _recordProgressController.add(_recordedWindows);
    } else {
      final pred = predict(w);
      _predictionController.add(pred);
    }
  }

  // --- capture ---------------------------------------------------------------

  /// Record labeled windows for [duration] (default 5 min). Stops any
  /// in-progress capture. Completes/saves when the timer fires or via
  /// [stopRecording].
  void startRecording(String label, {Duration duration = const Duration(minutes: 5)}) {
    label = label.trim();
    if (label.isEmpty) throw ArgumentError('label required');
    startListening();
    stopRecording(save: false);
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
    if (save && label != null && (_sessions[label]?.isNotEmpty ?? false)) {
      await persist();
    }
  }

  /// Drop a labeled capture entirely.
  Future<void> deleteLabel(String label) async {
    _sessions.remove(label);
    await persist();
  }

  // --- persistence -----------------------------------------------------------

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/watch_calibration.json');
  }

  Future<void> persist() async {
    try {
      final f = await _file();
      final doc = {
        'version': 1,
        'sessions': _sessions.map((label, ws) => MapEntry(label, ws.map((w) => w.toJson()).toList())),
      };
      await f.writeAsString(jsonEncode(doc));
    } catch (e) {
      Logger.debug('watch calibration persist failed: $e');
    }
  }

  Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final doc = jsonDecode(await f.readAsString());
      final sessions = (doc['sessions'] as Map?) ?? const {};
      _sessions.clear();
      sessions.forEach((label, ws) {
        _sessions['$label'] =
            ((ws as List?) ?? const []).map((w) => ImuWindow.fromJson(Map<String, dynamic>.from(w))).toList();
      });
    } catch (e) {
      Logger.debug('watch calibration load failed: $e');
    }
  }

  // --- prediction --------------------------------------------------------------

  /// Nearest per-label centroid over window features. Confidence is a
  /// softmax over negative distances; weak matches surface as low
  /// confidence rather than a hard wrong label.
  WatchPrediction? predict(ImuWindow w) {
    if (_sessions.isEmpty) return null;
    final f = w.features();
    final scores = <String, double>{};
    for (final e in _sessions.entries) {
      if (e.value.isEmpty) continue;
      // centroid
      final dims = f.length;
      final centroid = List<double>.filled(dims, 0);
      for (final cw in e.value) {
        final cf = cw.features();
        for (var i = 0; i < dims; i++) {
          centroid[i] += cf[i] / e.value.length;
        }
      }
      var d2 = 0.0;
      for (var i = 0; i < dims; i++) {
        final d = f[i] - centroid[i];
        d2 += d * d;
      }
      scores[e.key] = math.sqrt(d2);
    }
    if (scores.isEmpty) return null;
    final best = scores.entries.reduce((a, b) => a.value <= b.value ? a : b);
    final exps = scores.entries.map((e) => math.exp(-e.value)).toList();
    final sum = exps.fold<double>(0, (a, b) => a + b);
    final conf = sum > 0 ? math.exp(-best.value) / sum : 0.0;
    return WatchPrediction(label: best.key, confidence: conf, distance: best.value);
  }
}
