import 'package:flutter_test/flutter_test.dart';
import 'package:omi/thoth/watch_update_check.dart';

void main() {
  test('update is limited to the saved watch', () {
    expect(() => checkWatchTarget('AA:01', 'aa:01'), returnsNormally);
    for (final id in ['', 'AA:02', ' ', 'AA:01 ']) {
      expect(() => checkWatchTarget('AA:01', id), throwsStateError);
    }
    expect(() => checkWatchTarget('', ''), throwsStateError);
  });
  test('battery read fails closed for missing, malformed or low values', () {
    for (final b in <List<int>>[
      [],
      [50, 51],
      [101],
      [-1],
      [0],
      [49],
    ]) {
      expect(() => checkWatchBattery(b), throwsStateError);
    }
    for (final b in [50, 51, 100]) {
      expect(() => checkWatchBattery([b]), returnsNormally);
    }
  });
}
