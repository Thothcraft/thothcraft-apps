/// PCA projection model for the watch IMU classifier.
///
/// Ten consecutive 1s IMU windows (7 features each → a 70-dim vector) are
/// reduced by PCA to a 10-component vector. Live windows are projected with
/// the same basis and compared against the stored projections of the labeled
/// calibration captures — the watch path therefore only needs to emit the
/// classified activity label, never raw IMU.
library;

import 'dart:math' as math;

class ImuPcaModel {
  const ImuPcaModel({required this.mean, required this.basis});

  /// Column means of the training vectors (length = input dims).
  final List<double> mean;

  /// Top eigenvectors of the training covariance, each [mean].length long.
  final List<List<double>> basis;

  static const components = 10;

  int get inputDim => mean.length;

  List<double> project(List<double> v) {
    if (v.length != mean.length) throw ArgumentError('expected ${mean.length} dims, got ${v.length}');
    return [
      for (final b in basis)
        () {
          var sum = 0.0;
          for (var i = 0; i < b.length; i++) {
            sum += (v[i] - mean[i]) * b[i];
          }
          return sum;
        }(),
    ];
  }

  Map<String, dynamic> toJson() => {'mean': mean, 'basis': basis};

  factory ImuPcaModel.fromJson(Map<String, dynamic> j) {
    List<double> vec(Object? v) =>
        ((v as List?) ?? const []).map((e) => (e as num).toDouble()).toList();
    return ImuPcaModel(
      mean: vec(j['mean']),
      basis: [for (final b in (j['basis'] as List?) ?? const []) vec(b)],
    );
  }

  /// Fit mean + the top [components] eigenvectors of the covariance matrix of
  /// [vectors] (all the same length). Power iteration with re-orthogonalization
  /// against the already-found basis — deterministic, no dependencies.
  /// Returns null when there isn't enough data to span the component space.
  static ImuPcaModel? fit(List<List<double>> vectors, {int components = components}) {
    final n = vectors.length;
    if (n < components + 1 || vectors.isEmpty) return null;
    final d = vectors.first.length;
    if (d < components) return null;
    final mean = List<double>.filled(d, 0);
    for (final v in vectors) {
      for (var i = 0; i < d; i++) {
        mean[i] += v[i] / n;
      }
    }
    final cov = List.generate(d, (_) => List<double>.filled(d, 0));
    for (final v in vectors) {
      for (var i = 0; i < d; i++) {
        final di = v[i] - mean[i];
        if (di == 0) continue;
        for (var j = i; j < d; j++) {
          cov[i][j] += di * (v[j] - mean[j]);
        }
      }
    }
    final denom = math.max(1, n - 1);
    for (var i = 0; i < d; i++) {
      for (var j = i; j < d; j++) {
        cov[i][j] /= denom;
        cov[j][i] = cov[i][j];
      }
    }

    List<double> matvec(List<double> w) {
      final out = List<double>.filled(d, 0);
      for (var i = 0; i < d; i++) {
        var s = 0.0;
        final row = cov[i];
        for (var j = 0; j < d; j++) {
          s += row[j] * w[j];
        }
        out[i] = s;
      }
      return out;
    }

    double dot(List<double> a, List<double> b) {
      var s = 0.0;
      for (var i = 0; i < d; i++) {
        s += a[i] * b[i];
      }
      return s;
    }

    final basis = <List<double>>[];
    for (var c = 0; c < components; c++) {
      // Deterministic spread start so a degenerate first guess can't stall.
      var w = List<double>.filled(d, 0);
      for (var i = c; i < d; i += components) {
        w[i] = 1;
      }
      var lastLambda = 0.0;
      for (var it = 0; it < 300; it++) {
        final nw = matvec(w);
        for (final b in basis) {
          final proj = dot(nw, b);
          for (var i = 0; i < d; i++) {
            nw[i] -= proj * b[i];
          }
        }
        final norm = math.sqrt(dot(nw, nw));
        if (norm < 1e-12) break; // subspace exhausted
        for (var i = 0; i < d; i++) {
          nw[i] /= norm;
        }
        final lambda = dot(nw, matvec(nw));
        w = nw;
        if ((lambda - lastLambda).abs() < 1e-10 * (1 + lambda.abs())) break;
        lastLambda = lambda;
      }
      basis.add(w);
    }
    return ImuPcaModel(mean: mean, basis: basis);
  }
}
