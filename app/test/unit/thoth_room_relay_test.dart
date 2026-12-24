import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/thoth/room_client.dart';

void main() {
  group('resolveBrainBase', () {
    test('returns the edge URL while its health endpoint answers', () async {
      final base = await http.runWithClient(
        () => resolveBrainBase(edgeBase: 'http://10.0.0.200:18000/', cloudAuthBase: 'https://auth.example/'),
        () => MockClient((request) async {
          expect(request.url.path, '/v1/health');
          return http.Response('ok', 200);
        }),
      );
      expect(base, 'http://10.0.0.200:18000');
    });

    for (final probe in ['socket error', 'http 503']) {
      test('falls back to the cloud base when the edge probe fails ($probe)', () async {
        final base = await http.runWithClient(
          () => resolveBrainBase(edgeBase: 'http://10.0.0.200:18000', cloudAuthBase: 'https://auth.example/'),
          () => MockClient((request) async {
            if (probe == 'socket error') throw const SocketException('unreachable');
            return http.Response('down', 503);
          }),
        );
        expect(base, 'https://auth.example');
      });
    }

    test('returns empty when neither base is configured', () async {
      final base = await http.runWithClient(
        () => resolveBrainBase(edgeBase: '', cloudAuthBase: ''),
        () => MockClient((_) async => throw StateError('no probe expected')),
      );
      expect(base, isEmpty);
    });
  });

  group('RoomRelay url shape', () {
    test('on-LAN: single envelope to the edge /v1/nodes/{id}/api', () async {
      Uri? seen;
      Object? payload;
      final client = RoomClient(
        baseUrl: 'http://10.0.0.22:5000',
        relay: const RoomRelay(
          brainBase: 'http://10.0.0.200:18000',
          deviceId: 'room-1',
          authHeader: _header,
        ),
        httpClient: MockClient((request) async {
          seen = request.url;
          payload = jsonDecode(request.body);
          return http.Response('{"ok":true}', 200);
        }),
      );
      await client.health();
      expect(seen, Uri.parse('http://10.0.0.200:18000/v1/nodes/room-1/api'));
      expect(payload, {'method': 'GET', 'path': '/api/v1/health', 'body': null});
    });

    test('off-LAN: nested envelope cloud → edge uplink → Room1 relay', () async {
      Uri? seen;
      Object? payload;
      final client = RoomClient(
        baseUrl: 'http://10.0.0.22:5000',
        relay: const RoomRelay(
          brainBase: 'https://api.thothcraft.com',
          deviceId: 'room-1',
          authHeader: _header,
          viaNode: 'edge-brain-1',
        ),
        httpClient: MockClient((request) async {
          seen = request.url;
          payload = jsonDecode(request.body);
          return http.Response('{"ok":true}', 200);
        }),
      );
      await client.health();
      expect(seen, Uri.parse('https://api.thothcraft.com/v1/nodes/edge-brain-1/api'));
      expect(payload, {
        'method': 'POST',
        'path': '/v1/nodes/room-1/api',
        'body': {'method': 'GET', 'path': '/api/v1/health', 'body': null},
      });
    });
  });
}

Future<String> _header() async => 'Bearer t';
