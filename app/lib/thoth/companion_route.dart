// Map the account's approved Edge Brain to its existing node tunnel.
// A phone must never route a workspace command to Room1 or guess between brains.

class CompanionRoute {
  const CompanionRoute(this.endpoint, this.payload);
  final Uri endpoint;
  final Map<String, dynamic> payload;

  static const path = '/v1/thoth/companion';

  static String selectBrain(List<dynamic> devices, {String pinned = ''}) {
    final candidates = <String>{};
    for (final entry in devices.whereType<Map>()) {
      if (entry['approved'] != true) continue;
      if (!const {'edge-brain', 'edge_brain'}.contains(entry['device_type'])) continue;
      final id = entry['device_uuid'] ?? entry['device_id'];
      if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id)) continue;
      if (pinned.isEmpty || pinned == id) candidates.add(id);
    }
    if (candidates.isEmpty) throw StateError('Pair your Edge Brain with this account.');
    if (candidates.length != 1) throw StateError('Select one Edge Brain with THOTH_EDGE_DEVICE_ID.');
    return candidates.single;
  }

  static CompanionRoute relay(Uri cloud, String id, Map<String, dynamic> data) {
    if (cloud.origin != 'https://api.thothcraft.com' ||
        cloud.userInfo.isNotEmpty ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id)) {
      throw StateError('Invalid Edge Brain route');
    }
    return CompanionRoute(cloud.resolve('/v1/nodes/$id/api'), {'method': 'POST', 'path': path, 'body': data});
  }
}
