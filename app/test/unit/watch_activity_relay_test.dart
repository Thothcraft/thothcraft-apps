import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:omi/thoth/watch_activity_relay.dart';
import 'package:omi/thoth/watch_calibration.dart';

ImuDiagnostics diag({double still = 0, ImuDecision decision = ImuDecision.accepted}) {
  final window = ImuWindow(started: 0, xs: List.filled(10, 0.0), ys: List.filled(10, 0.0), zs: List.filled(10, 1.0));
  return ImuDiagnostics(
    window: window,
    durationSeconds: 1,
    features: window.features(),
    matches: [WatchPrediction('sitting', 1.2), WatchPrediction('walking', 3.0)],
    decision: decision,
    consecutive: 3,
    stillSeconds: still,
  );
}

void main() {
  const settings = ImuDetectionSettings();

  test('labels: accepted, unrecognized, not worn wins', () {
    expect(WatchActivityRelay.labelFor(diag()), 'Sitting');
    expect(WatchActivityRelay.labelFor(diag(decision: ImuDecision.tooFar)), 'Unrecognized movement');
    expect(WatchActivityRelay.labelFor(diag(decision: ImuDecision.settling)), isNull);
    expect(WatchActivityRelay.labelFor(diag(still: 130)), 'Not worn');
  });

  test('event detail carries the Advanced IMU statistics', () {
    final e = WatchActivityRelay.eventFor(diag(), settings, 'Sitting', DateTime.utc(2026, 1, 1));
    expect(e['kind'], 'activity');
    final d = jsonDecode(e['detail'] as String) as Map;
    expect(d['distance'], 1.2);
    expect(d['label_gap'], 1.8);
    expect(d['samples'], 10);
    expect((d['matches'] as Map).keys, ['sitting', 'walking']);
    expect(d['axis_std_g'], {'x': 0.0, 'y': 0.0, 'z': 0.0});
  });

  test('posts on change and once per heartbeat when steady', () async {
    final sent = <String>[];
    final relay = WatchActivityRelay(post: (e) async {
      sent.add(e['label'] as String);
      return true;
    });
    final t0 = DateTime(2026, 1, 1, 12);
    await relay.handle(diag(), settings, now: t0);
    await relay.handle(diag(), settings, now: t0.add(const Duration(seconds: 30)));
    await relay.handle(diag(), settings, now: t0.add(const Duration(seconds: 61)));
    await relay.handle(diag(still: 200), settings, now: t0.add(const Duration(seconds: 62)));
    expect(sent, ['Sitting', 'Sitting', 'Not worn']);
  });
}
