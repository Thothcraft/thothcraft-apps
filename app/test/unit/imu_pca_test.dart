import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:omi/thoth/imu_pca.dart';

double _gauss(math.Random r) {
  // Box-Muller
  final u1 = math.max(r.nextDouble(), 1e-12), u2 = r.nextDouble();
  return math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2);
}

void main() {
  List<double> unit(int dim, int at) {
    final v = List<double>.filled(dim, 0);
    v[at] = 1;
    return v;
  }

  double norm(List<double> v) => math.sqrt(v.fold<double>(0, (s, x) => s + x * x));
  double dot(List<double> a, List<double> b) => [for (var i = 0; i < a.length; i++) a[i] * b[i]].fold(0.0, (s, x) => s + x);

  test('basis vectors are orthonormal', () {
    final rnd = math.Random(7);
    final vectors = [for (var i = 0; i < 60; i++) List.generate(70, (_) => _gauss(rnd))];
    final model = ImuPcaModel.fit(vectors)!;
    expect(model.basis.length, ImuPcaModel.components);
    for (final b in model.basis) {
      expect(norm(b), closeTo(1, 1e-6));
      for (final other in model.basis) {
        if (!identical(b, other)) expect(dot(b, other).abs(), lessThan(1e-6));
      }
    }
  });

  test('project returns 10 components and is deterministic', () {
    final rnd = math.Random(3);
    final vectors = [for (var i = 0; i < 40; i++) List.generate(70, (_) => _gauss(rnd))];
    final model = ImuPcaModel.fit(vectors)!;
    final p = model.project(vectors.first);
    expect(p.length, 10);
    expect(model.project(vectors.first), p);
  });

  test('projections separate two activity clusters', () {
    final rnd = math.Random(11);
    List<double> cluster(List<double> dir, double scale) =>
        [for (var i = 0; i < 70; i++) dir[i] * (1 + _gauss(rnd) * 0.05) + _gauss(rnd) * 0.01];
    final dirA = unit(70, 0), dirB = unit(70, 1);
    final a = [for (var i = 0; i < 40; i++) cluster(dirA, 1)];
    final b = [for (var i = 0; i < 40; i++) cluster(dirB, 1)];
    final model = ImuPcaModel.fit([...a, ...b])!;
    double dist(List<double> p, List<List<double>> ps) =>
        ps.map((q) => math.sqrt([for (var i = 0; i < 10; i++) (p[i] - q[i]) * (p[i] - q[i])].fold(0.0, (s, x) => s + x))).reduce(math.min);
    final pa = a.map(model.project).toList();
    final pb = b.map(model.project).toList();
    for (final v in a.take(5)) {
      final p = model.project(v);
      expect(dist(p, pa), lessThan(dist(p, pb)));
    }
  });

  test('fit refuses too little data; fromJson round-trips', () {
    expect(ImuPcaModel.fit([unit(70, 0), unit(70, 1)]), isNull);
    final rnd = math.Random(5);
    final vectors = [for (var i = 0; i < 30; i++) List.generate(70, (_) => _gauss(rnd))];
    final model = ImuPcaModel.fit(vectors)!;
    final restored = ImuPcaModel.fromJson(model.toJson());
    expect(restored.project(vectors.first), model.project(vectors.first));
  });
}
