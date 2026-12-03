/// Saved BLE peers for the thoth fleet (room node + watch).
///
/// Mirrors the pendant's fast-connect path: once a device has been
/// connected manually once, its MAC is persisted and handed to the
/// native saved-reconnect machinery (manageDevice +
/// configureSavedReconnect). OmiBleForegroundService then reconnects
/// on the peer's advert with autoConnect — no scan, no taps.
library;

import 'dart:async';

import 'package:omi/backend/preferences.dart';
import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/utils/logger.dart';

class SavedBlePeers {
  SavedBlePeers._();

  static const String roomIdKey = 'thothRoomBleId';
  static const String watchIdKey = 'thothWatchBleId';

  static final BleHostApi _api = BleHostApi();

  static String get roomId => SharedPreferencesUtil().getString(roomIdKey);
  static String get watchId => SharedPreferencesUtil().getString(watchIdKey);

  /// Persist [id] under [key], arm native auto-connect for it, and ask
  /// for a CompanionDeviceManager association ONCE EVER per device —
  /// a dismissed dialog must not re-prompt on later onboard attempts.
  static Future<void> save(String key, String id) async {
    if (id.isEmpty) return;
    await SharedPreferencesUtil().saveString(key, id);
    await arm(id);
    final askedKey = 'thothCdmAsked_${id.toUpperCase()}';
    if (SharedPreferencesUtil().getBool(askedKey) == true) return;
    await SharedPreferencesUtil().saveBool(askedKey, true);
    try {
      await _api.requestCompanionDeviceAssociation(id);
    } catch (e) {
      Logger.debug('SavedBlePeers: CDM association $id failed: $e');
    }
  }

  /// Drop the saved id and disarm native reconnect for it.
  static Future<void> forget(String key) async {
    final id = SharedPreferencesUtil().getString(key);
    await SharedPreferencesUtil().saveString(key, '');
    if (id.isEmpty) return;
    try {
      await _api.configureSavedReconnect(id, false);
    } catch (e) {
      Logger.debug('SavedBlePeers: disarm $id failed: $e');
    }
  }

  /// Arm native saved-reconnect for one BLE address (idempotent):
  /// manageDevice registers it with the foreground service, then
  /// autoConnect-style retries + appear events reconnect on advert.
  static Future<void> arm(String id) async {
    if (id.isEmpty) return;
    try {
      await _api.manageDevice(id, false);
    } catch (e) {
      Logger.debug('SavedBlePeers: manageDevice $id failed: $e');
    }
    try {
      await _api.configureSavedReconnect(id, true);
    } catch (e) {
      Logger.debug('SavedBlePeers: configureSavedReconnect $id failed: $e');
    }
  }

  /// Arm every saved peer — call at app start and on resume so a
  /// powered-on room node or watch links without user interaction.
  static Future<void> armAll() async {
    await arm(roomId);
    await arm(watchId);
  }
}
