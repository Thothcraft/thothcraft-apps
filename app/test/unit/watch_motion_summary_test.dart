import 'package:flutter_test/flutter_test.dart';
import 'package:omi/thoth/watch_calibration.dart';
import 'package:omi/thoth/watch_activity_relay.dart';

void main() {
  List<double> features(double z, double motion) => [0, 0, z, motion, motion, motion, motion];
  List<double> group(double z, double motion) =>
      WatchCalibration.summary([for (var i = 0; i < 10; i++) ...features(z, motion)]);

  test('one movement spike and its position do not dominate ten quiet seconds', () {
    final quiet = group(1, .5);
    for (var j = 0; j < 10; j++) {
      final raw = [for (var i = 0; i < 10; i++) ...features(1, i == j ? 5 : .5)];
      expect(WatchCalibration.summary(raw), quiet);
    }
    expect(WatchCalibration.difference(quiet, group(1, 4), 'walking'), greaterThan(3));
  });

  test('resting face down matches an unworn watch but a moving wrist does not', () {
    expect(WatchCalibration.difference(group(-1, .4), group(1, .4), 'unworn'), 0);
    expect(WatchCalibration.difference(group(-1, 2), group(1, .4), 'unworn'), greaterThan(3));
    expect(WatchCalibration.difference(group(-1, .4), group(1, .4), 'sitting'), greaterThan(3));
  });

  test('zero readings cannot create a motion profile or an unworn event', () {
    final zeros = List.filled(12, 0.0);
    final invalid = ImuWindow(started: 0, xs: zeros, ys: zeros, zs: zeros);
    expect(WatchCalibration.groupVector(List.filled(10, invalid)), isNull);
    final valid = ImuWindow(started: 0, xs: zeros, ys: zeros, zs: List.filled(12, 1.0));
    ImuDiagnostics reading(ImuDecision decision) => ImuDiagnostics(
      window: valid, durationSeconds: 10, features: group(1, .5), matches: [WatchPrediction('unworn', .1)],
      decision: decision, consecutive: 5, stillSeconds: 130,
    );
    expect(WatchActivityRelay.labelFor(reading(ImuDecision.recording)), isNull);
    expect(WatchActivityRelay.labelFor(reading(ImuDecision.accepted)), 'Not worn');
  });
}
