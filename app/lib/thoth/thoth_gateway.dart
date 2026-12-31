import 'dart:convert';
import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';

class ThothGateway {
  static Uri uri(String route) {
    final base = Env.apiBaseUrl;
    if (base == null) throw StateError('Edge Brain is not configured');
    return Uri.parse(base.endsWith('/') ? base : '$base/').resolve('v1/thoth/$route');
  }

  static Future<Map<String, dynamic>> call(String route, {Map<String, dynamic>? body}) async {
    final response = await makeApiCall(
      url: uri(route).toString(), headers: const {}, method: body == null ? 'GET' : 'POST',
      body: body == null ? '' : jsonEncode(body), signOutOn401: false,
      retries: 0, retryServerErrors: false, timeout: Duration(seconds: route == 'companion' ? 42 : 15),
    );
    if (response == null || response.statusCode ~/ 100 != 2) {
      if (route == 'companion' && response != null) {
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
