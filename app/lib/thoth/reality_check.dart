/// Reality checks (dream cultivation) — on a preset period the phone plays
/// the signature bell, raises a local "Are you currently dreaming?"
/// notification, and pushes the same prompt to the paired watch over ANS.
/// No extra page or dashboard — the check is the surface.
library;

import 'dart:async';

import 'package:awesome_notifications/awesome_notifications.dart';
import 'package:just_audio/just_audio.dart';

import 'package:omi/app_globals.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/thoth/watch_link.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/utils/logger.dart';

class RealityCheckService {
  RealityCheckService._();
  static final RealityCheckService instance = RealityCheckService._();

  static const bellAsset = 'assets/sounds/thoth_signature_bell.mp3';
  static const _enabledKey = 'thothRealityCheckEnabled';
  static const _periodKey = 'thothRealityCheckPeriodMin';
  static const _notificationId = 77;

  /// Default cadence: a bell every 90 minutes while the app runs.
  static const defaultPeriod = Duration(minutes: 90);
  static const _minPeriod = Duration(minutes: 5);
  static const _maxPeriod = Duration(hours: 12);

  /// Injectable seams for hermetic tests.
  Future<void> Function()? playBell;
  Future<void> Function(String prompt)? notifyApp;
  Future<void> Function(String prompt)? notifyWatch;

  AudioPlayer? _player;
  Timer? _timer;
  bool _firing = false;

  bool get enabled => SharedPreferencesUtil().getBool(_enabledKey, defaultValue: true);
  Duration get period {
    final minutes = SharedPreferencesUtil().getInt(_periodKey, defaultValue: defaultPeriod.inMinutes);
    return Duration(minutes: minutes.clamp(_minPeriod.inMinutes, _maxPeriod.inMinutes));
  }

  /// Arm the periodic check (idempotent). Called from the Thoth home.
  void start() {
    _timer?.cancel();
    if (!enabled) return;
    _timer = Timer.periodic(period, (_) => unawaited(fire()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> setEnabled(bool value) async {
    await SharedPreferencesUtil().saveBool(_enabledKey, value);
    start();
  }

  Future<void> setPeriod(Duration value) async {
    await SharedPreferencesUtil().saveInt(_periodKey, value.inMinutes);
    start();
  }

  /// One check: bell → phone notification → watch alert. Each channel is
  /// best-effort — a dead watch or denied notification permission must not
  /// silence the others.
  Future<void> fire({String? prompt}) async {
    prompt ??= globalNavigatorKey.currentContext?.l10n.realityCheckPrompt ??
        'Are you currently dreaming?';
    if (_firing) return;
    _firing = true;
    try {
      await (playBell ?? _playBell)();
      await (notifyApp ?? _notifyApp)(prompt);
      await (notifyWatch ?? _notifyWatch)(prompt);
    } catch (e) {
      Logger.debug('reality check failed: $e');
    } finally {
      _firing = false;
    }
  }

  Future<void> _playBell() async {
    try {
      final player = _player ??= AudioPlayer();
      await player.stop();
      await player.setAsset(bellAsset);
      unawaited(player.play());
    } catch (e) {
      Logger.debug('reality check bell failed: $e');
    }
  }

  Future<void> _notifyApp(String prompt) async {
    try {
      final allowed = await AwesomeNotifications().isNotificationAllowed();
      if (!allowed) return;
      await AwesomeNotifications().createNotification(
        content: NotificationContent(
          id: _notificationId,
          channelKey: 'channel',
          title: 'Thoth',
          body: prompt,
          wakeUpScreen: true,
          category: NotificationCategory.Reminder,
        ),
      );
    } catch (e) {
      Logger.debug('reality check notification failed: $e');
    }
  }

  Future<void> _notifyWatch(String prompt) async {
    try {
      final watch = WatchImuLink.instance;
      if (watch.connected) await watch.showThoth(prompt);
    } catch (e) {
      Logger.debug('reality check watch alert failed: $e');
    }
  }
}
