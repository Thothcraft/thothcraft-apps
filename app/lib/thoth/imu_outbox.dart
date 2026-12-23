import 'dart:async';
import 'dart:collection';

import 'package:omi/utils/logger.dart';

/// A bounded, single-flight queue for captured windows. The head is retained
/// until the receiver confirms it. IDs and capture times survive retries.
class ImuOutbox {
  ImuOutbox(this._post, {this.capacity = 128, this.retryDelay = const Duration(seconds: 5)})
      : assert(capacity > 0);

  final Future<void> Function(Map<String, dynamic>) _post;
  final int capacity;
  final Duration retryDelay;
  final Queue<Map<String, dynamic>> _pending = Queue();
  Timer? _retry;
  bool _sending = false;
  int dropped = 0;
  int get pending => _pending.length;

  void enqueue(Map<String, dynamic> observation) {
    if (_pending.length >= capacity) {
      // Never evict an in-flight head, or mistake the next window for its ack.
      dropped++;
      Logger.debug('IMU outbox full; dropped window ($dropped total)');
      return;
    }
    _pending.addLast(observation);
    unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_sending || _retry != null || _pending.isEmpty) return;
    _sending = true;
    try {
      while (_pending.isNotEmpty) {
        final head = _pending.first;
        await _post(head);
        // clear() may have been called while the request was in flight.
        if (_pending.isNotEmpty && identical(_pending.first, head)) {
          _pending.removeFirst();
        }
      }
    } catch (e) {
      Logger.debug('IMU outbox post failed; retaining pending windows: $e');
      if (_pending.isNotEmpty) {
        _retry ??= Timer(retryDelay, () {
          _retry = null;
          unawaited(_drain());
        });
      }
    } finally {
      _sending = false;
    }
  }

  /// Explicit detach: abandon this session's windows rather than send them
  /// to a different device/account. A completed request cannot be recalled.
  void clear() {
    if (_pending.isNotEmpty) {
      Logger.debug('IMU outbox cleared: ${_pending.length} pending windows');
    }
    _pending.clear();
    _retry?.cancel();
    _retry = null;
  }
}
