import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/thoth/watch_calibration.dart';

void main() {
  test('Principal-axis motion and temporal differences survive axis rotation', () {
    final rising = List<double>.generate(11, (i) => i * 0.01 - 0.05);
    final zero = List<double>.filled(11, 0);
    final gravity = List<double>.filled(11, 1);
    final original = ImuWindow(started: 0, xs: rising, ys: zero, zs: gravity).features();
    final rotated = ImuWindow(started: 0, xs: gravity, ys: rising, zs: zero).features();

    expect(original.take(3), orderedEquals([closeTo(0, 1e-8), closeTo(0, 1e-8), closeTo(1, 1e-8)]));
    expect(rotated.take(3), orderedEquals([closeTo(1, 1e-8), closeTo(0, 1e-8), closeTo(0, 1e-8)]));
    for (var i = 3; i < original.length; i++) {
      expect(original[i], closeTo(rotated[i], 1e-7));
    }
    expect(original[3], closeTo(math.log(1 + math.sqrt(0.001) / 0.002), 1e-7));
    expect(original[4], closeTo(0, 1e-7));
    expect(original[5], closeTo(0, 1e-7));
    expect(original[6], closeTo(math.log(6), 1e-7));
  });

  test('Sensitivity explains rejection and can be saved and restored', () {
    const defaults = ImuDetectionSettings();
    final close = [WatchPrediction('sitting', 1.7), WatchPrediction('unworn', 1.9)];
    final distant = [WatchPrediction('sitting', 2.1), WatchPrediction('unworn', 3.0)];

    expect(defaults.evaluate(close), ImuDecision.ambiguous);
    expect(defaults.evaluate(distant), ImuDecision.tooFar);
    expect(defaults.evaluate([close.first]), ImuDecision.needsCalibration);

    final adjusted =
        defaults.copyWith(maxDistance: 2.5, minMargin: 0.15, consecutiveWindows: 2, orientationWeight: 1.5);
    final restored = ImuDetectionSettings.fromJson(adjusted.toJson());
    expect(restored.evaluate(close), ImuDecision.accepted);
    expect(restored.evaluate(distant), ImuDecision.accepted);
    expect(restored.toJson(), adjusted.toJson());
    expect(
        defaults.copyWith(minMargin: 0).evaluate([close.first, WatchPrediction('unworn', 1.7)]), ImuDecision.ambiguous);
  });

  test('Stationary windows contain orientation and zero motion', () {
    final zeros = List<double>.filled(10, 0);
    final down = List<double>.filled(10, -1);
    final window = ImuWindow(started: 0, xs: zeros, ys: zeros, zs: down);
    expect(window.usable, isTrue);
    expect(window.features(), [0, 0, -1, 0, 0, 0, 0]);
  });
}
