// Check that only a paired Edge Brain can receive the phone workspace.
// Exercise the node relay envelope without a network connection.

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/thoth/companion_route.dart';

void main() {
  final cloud = Uri.parse('https://api.thothcraft.com/');
  const brain = {'approved': true, 'device_uuid': 'pc-1', 'device_type': 'edge-brain'};
  const room = {'approved': true, 'device_uuid': 'room1', 'device_type': 'room'};
  const second = {'approved': true, 'device_id': 'pc-2', 'device_type': 'edge_brain'};

  test('routes a fixed workspace request to the paired brain', () {
    final id = CompanionRoute.selectBrain([room, brain]);
    final route = CompanionRoute.relay(cloud, id, {'action': 'sync'});
    expect(route.endpoint.toString(), 'https://api.thothcraft.com/v1/nodes/pc-1/api');
    expect(route.payload, {
      'method': 'POST',
      'path': '/v1/thoth/companion',
      'body': {'action': 'sync'}
    });
  });

  test('refuses an unknown, unpaired or ambiguous destination', () {
    expect(
        () => CompanionRoute.selectBrain([
              {...brain, 'approved': false}
            ]),
        throwsStateError);
    expect(() => CompanionRoute.selectBrain([room]), throwsStateError);
    expect(() => CompanionRoute.selectBrain([brain, second]), throwsStateError);
    expect(() => CompanionRoute.selectBrain([brain, room], pinned: 'room1'), throwsStateError);
    expect(CompanionRoute.selectBrain([brain, second], pinned: 'pc-2'), 'pc-2');
  });

  test('rejects untrusted hosts and traversal in device identifiers', () {
    expect(() => CompanionRoute.relay(Uri.parse('https://api.thothcraft.com.invalid'), 'pc-1', {}), throwsStateError);
    expect(() => CompanionRoute.relay(cloud, '../room1', {}), throwsStateError);
  });
}
