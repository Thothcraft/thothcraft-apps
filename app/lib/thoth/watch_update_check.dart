void checkWatchTarget(String target, String saved) {
  if (saved.trim().isEmpty || target.toLowerCase() != saved.toLowerCase()) {
    throw StateError(
      'The saved watch changed. Check the pairing and try again.',
    );
  }
}

void checkWatchBattery(List<int> value) {
  if (value.length != 1 || value.first < 0 || value.first > 100) {
    throw StateError('Could not check watch battery. Reconnect and try again.');
  }
  if (value.first < 50) {
    throw StateError(
      'Watch battery is ${value.first}%. Charge it to at least 50%.',
    );
  }
}
