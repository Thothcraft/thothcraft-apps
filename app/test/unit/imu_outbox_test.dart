import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/thoth/imu_outbox.dart';
import 'package:omi/thoth/watch_calibration.dart';

void main() {
  test('all-zero calibration windows are unusable, gravity is valid', () {
    final zero = List<double>.filled(16, 0);
    expect(ImuWindow(started: 1, xs: zero, ys: zero, zs: zero).usable, isFalse);
    expect(ImuWindow(started: 1, xs: zero, ys: zero, zs: List<double>.filled(16, 1)).usable, isTrue);
  });

  test('in-flight and failed uploads retain ordered windows, with stable IDs', () async {
    final first = Completer<void>();
    final done = Completer<void>();
    final attempts = <String>[];
    final outbox = ImuOutbox((obs) async {
      final id = obs['id'] as String;
      attempts.add(id);
      if (attempts.length == 1) await first.future;
      if (attempts.length == 1) throw StateError('offline');
      if (id == 'b') done.complete();
    }, retryDelay: const Duration(milliseconds: 1));
    outbox.enqueue({'id': 'a'});
    outbox.enqueue({'id': 'b'});
    expect(outbox.pending, 2);
    first.complete();
    await done.future.timeout(const Duration(seconds: 2));
    await Future<void>.delayed(Duration.zero);
    expect(attempts, ['a', 'a', 'b']);
    expect(outbox.pending, 0);
    outbox.clear();
  });
}
