import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:omi/backend/http/shared.dart';
import 'package:omi/thoth/companion_route.dart';
import 'package:omi/env/env.dart';

class ThothGateway {
  static String? _edgeId;
  static String? _owner;
  static DateTime? _expires;

  static Future<String> _resolveBrain(Uri cloud) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final now = DateTime.now();
    if (uid != null && uid == _owner && _edgeId != null && _expires?.isAfter(now) == true) return _edgeId!;
    final listing = await makeApiCall(
      url: cloud.resolve('/api/device/list?include_offline=true').toString(),
      headers: const {},
      method: 'GET',
      body: '',
      retries: 0,
      signOutOn401: false,
      timeout: const Duration(seconds: 8),
    );
    if (listing == null || listing.statusCode != 200 || FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Sign in to your Edge Brain account.');
    }
    final devices = (jsonDecode(listing.body) as Map)['devices'] as List;
    final id = CompanionRoute.selectBrain(devices, pinned: const String.fromEnvironment('THOTH_EDGE_DEVICE_ID'));
    _owner = uid;
    _edgeId = id;
    _expires = now.add(const Duration(minutes: 1));
    return id;
  }

  static Uri uri(String route) {
    final base = Env.apiBaseUrl;
    if (base == null) throw StateError('Edge Brain is not configured');
    return Uri.parse(base.endsWith('/') ? base : '$base/').resolve('v1/thoth/$route');
  }

  static Future<Map<String, dynamic>> call(String route, {Map<String, dynamic>? body}) async {
    var endpoint = uri(route);
    if (route == 'companion' && body != null && endpoint.origin == 'https://api.thothcraft.com') {
      final id = await _resolveBrain(endpoint);
      final request = CompanionRoute.relay(endpoint, id, body);
      endpoint = request.endpoint;
      body = request.payload;
    }
    final response = await makeApiCall(
      url: endpoint.toString(),
      headers: const {},
      method: body == null ? 'GET' : 'POST',
      body: body == null ? '' : jsonEncode(body),
      signOutOn401: false,
      retries: 0,
      retryServerErrors: false,
      timeout: Duration(seconds: route == 'companion' ? 42 : 15),
    );
    if (response == null || response.statusCode ~/ 100 != 2) {
      if (route == 'companion' && response != null) {
        if (response.statusCode == 403 || response.statusCode == 404) _edgeId = null;
        if (response.statusCode == 410) throw StateError('Relay disabled. Connect directly to Edge Brain.');
        final decoded = utf8.decode(response.bodyBytes, allowMalformed: true);
        try {
          final doc = jsonDecode(decoded);
          if (doc is Map && doc['detail'] is String) throw StateError(doc['detail'] as String);
        } on FormatException {
          // Network errors may come back as HTML.
        }
      }
      throw StateError('Thoth unavailable (${response?.statusCode ?? "offline"})');
    }
    return Map<String, dynamic>.from(jsonDecode(response.body) as Map);
  }
}
