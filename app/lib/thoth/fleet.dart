/// The Thothcraft device fleet: Room1 (room hub), Necklace (pendant),
/// Watch, and Earbuds. The app works with any subset; each role reports
/// whether it is linked right now so the home header and the devices sheet
/// show one honest status per device.
library;

import 'package:omi/backend/schema/bt_device/bt_device.dart';

enum FleetRole { room1, necklace, watch, earbuds }

enum FleetLink {
  /// Streaming to the app (directly or through Room1).
  connected,

  /// Seen over BLE but not linked yet.
  nearby,

  /// Set up before, not reachable now.
  offline,

  /// Never set up on this account.
  notSetUp,
}

extension FleetRoleInfo on FleetRole {
  String get label => switch (this) {
        FleetRole.room1 => 'Room1',
        FleetRole.necklace => 'Necklace',
        FleetRole.watch => 'Watch',
        FleetRole.earbuds => 'Earbuds',
      };

  String get iconAsset => switch (this) {
        FleetRole.room1 => 'assets/images/device-room1.png',
        FleetRole.necklace => 'assets/images/device-necklace.png',
        FleetRole.watch => 'assets/images/device-watch.png',
        FleetRole.earbuds => 'assets/images/device-earbuds.png',
      };

  /// What the role adds when present — shown in the devices sheet.
  String get adds => switch (this) {
        FleetRole.room1 => 'Indoor presence, room layout, and activity sensing',
        FleetRole.necklace => 'Conversations and voice memories',
        FleetRole.watch => 'Posture and activity (stand / sit / sleep), heart rate',
        FleetRole.earbuds => 'Head motion and private voice replies',
      };
}

class FleetMember {
  const FleetMember(this.role, this.link, {this.detail});

  final FleetRole role;
  final FleetLink link;
  final String? detail;

  bool get isConnected => link == FleetLink.connected;
}

/// Combine the direct BLE device (necklace) and Room1's view of the
/// wearables into one status per role.
List<FleetMember> computeFleet({
  required BtDevice? connectedDevice,
  required BtDevice? pairedDevice,
  required bool roomConfigured,
  required bool roomConnected,
  required Map<String, dynamic> roomBle,
  bool roomBleNearby = false,
  bool watchPhoneLinked = false,
  bool watchSaved = false,
  bool budsPhoneLinked = false,
}) {
  // Necklace — the phone's own BLE link.
  final necklaceLink = connectedDevice != null && connectedDevice.type != DeviceType.room1
      ? FleetLink.connected
      : (pairedDevice != null && pairedDevice.id.isNotEmpty ? FleetLink.offline : FleetLink.notSetUp);

  final room = !roomConfigured
      ? (roomBleNearby ? FleetLink.nearby : FleetLink.notSetUp)
      : (roomConnected ? FleetLink.connected : (roomBleNearby ? FleetLink.nearby : FleetLink.offline));

  FleetLink wearable(String kind, List<String> nameHints) {
    // The phone-side link counts as connected even with Room1 offline —
    // the device pages relay its data to the node (LAN or Brain relay).
    final phoneLinked = kind == 'watch'
        ? watchPhoneLinked
        : kind == 'earbuds'
            ? budsPhoneLinked
            : false;
    if (phoneLinked) return FleetLink.connected;
    final saved = kind == 'watch' && watchSaved;
    if (!roomConnected) return (saved || roomConfigured) ? FleetLink.offline : FleetLink.notSetUp;
    final links = roomBle['links'];
    if (links is List) {
      for (final l in links) {
        if (l is Map && l['kind'] == kind) {
          return l['connected'] == true ? FleetLink.connected : FleetLink.offline;
        }
      }
    }
    bool matches(Object? row) {
      if (row is! Map) return false;
      final k = '${row['kind'] ?? ''}'.toLowerCase();
      final n = '${row['name'] ?? ''}'.toLowerCase();
      return k == kind || nameHints.any(n.contains);
    }

    final seen = roomBle['seen_now'];
    if (seen is List && seen.any(matches)) return FleetLink.nearby;
    final known = roomBle['known'];
    if (known is List && known.any(matches)) return FleetLink.offline;
    return saved ? FleetLink.offline : FleetLink.notSetUp;
  }

  return [
    FleetMember(FleetRole.room1, room),
    FleetMember(FleetRole.necklace, necklaceLink, detail: connectedDevice?.name ?? pairedDevice?.name),
    FleetMember(FleetRole.watch, wearable('watch', const ['infinitime', 'pinetime', 'watch'])),
    FleetMember(FleetRole.earbuds, wearable('earbuds', const ['pinebuds', 'gadpods', 'buds'])),
  ];
}

String fleetLinkLabel(FleetLink link) => switch (link) {
      FleetLink.connected => 'Connected',
      FleetLink.nearby => 'Nearby — not linked',
      FleetLink.offline => 'Not connected',
      FleetLink.notSetUp => 'Not set up',
    };
