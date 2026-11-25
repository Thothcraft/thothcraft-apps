/// Thothcraft Google integrations — Calendar and Gmail.
///
/// Unlike the omi-era integrations (Brain-side OAuth + dead routes), the
/// grant lives on the phone: the app requests incremental scopes on the
/// already-signed-in Google account, fetches events/messages directly
/// from Google's APIs, and posts them to Brain ``/v1/activity`` so they
/// join the cross-device timeline (and the room1 assistant context).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

import 'package:omi/backend/http/shared.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/env.dart';
import 'package:omi/utils/logger.dart';

class GoogleIntegration {
  GoogleIntegration._();
  static final GoogleIntegration instance = GoogleIntegration._();

  static const calendarScope = 'https://www.googleapis.com/auth/calendar.readonly';
  static const gmailScope = 'https://www.googleapis.com/auth/gmail.readonly';

  static const _calendarKey = 'thothGcalConnected';
  static const _gmailKey = 'thothGmailConnected';

  final GoogleSignIn _gsi = GoogleSignIn(
      scopes: const ['profile', 'email', calendarScope, gmailScope]);

  bool get calendarConnected =>
      SharedPreferencesUtil().getBool(_calendarKey);
  bool get gmailConnected => SharedPreferencesUtil().getBool(_gmailKey);

  /// Grant a scope on the signed-in Google account. Returns false when the
  /// user isn't signed in or declines the consent screen.
  Future<bool> _grant(List<String> scopes) async {
    try {
      var account = await _gsi.signInSilently();
      account ??= await _gsi.signIn();
      if (account == null) return false;
      if (await _gsi.canAccessScopes(scopes)) return true;
      return await _gsi.requestScopes(scopes);
    } catch (e) {
      Logger.debug('GoogleIntegration grant failed: $e');
      return false;
    }
  }

  Future<Map<String, String>?> _headers() async {
    final account = _gsi.currentUser ?? await _gsi.signInSilently();
    if (account == null) return null;
    return await account.authHeaders;
  }

  Future<bool> connectCalendar() async {
    if (!await _grant(const [calendarScope])) return false;
    await SharedPreferencesUtil().saveBool(_calendarKey, true);
    await syncCalendar(); // first pull right away
    return true;
  }

  Future<bool> connectGmail() async {
    if (!await _grant(const [gmailScope])) return false;
    await SharedPreferencesUtil().saveBool(_gmailKey, true);
    await syncGmail();
    return true;
  }

  Future<void> disconnectCalendar() =>
      SharedPreferencesUtil().saveBool(_calendarKey, false);
  Future<void> disconnectGmail() =>
      SharedPreferencesUtil().saveBool(_gmailKey, false);

  /// Next 7 days of primary-calendar events → Brain activity timeline.
  Future<int> syncCalendar() async {
    final headers = await _headers();
    if (headers == null) return 0;
    final now = DateTime.now().toUtc();
    final until = now.add(const Duration(days: 7));
    final uri = Uri.parse(
        'https://www.googleapis.com/calendar/v3/calendars/primary/events'
        '?timeMin=${now.toIso8601String()}&timeMax=${until.toIso8601String()}'
        '&singleEvents=true&orderBy=startTime&maxResults=50');
    try {
      final resp = await http.get(uri, headers: headers).timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) {
        Logger.debug('calendar fetch: ${resp.statusCode}');
        return 0;
      }
      final items = (jsonDecode(resp.body)['items'] as List?) ?? const [];
      final events = <Map<String, dynamic>>[
        for (final it in items)
          if (it is Map)
            {
              'ts': '${(it['start'] is Map ? (it['start']['dateTime'] ?? it['start']['date']) : '')}',
              'device': 'phone', 'kind': 'digital',
              'label': 'Calendar: ${it['summary'] ?? 'event'}',
              'detail': '${it['location'] ?? ''}'.trim(),
            },
      ];
      return await _postActivity(events);
    } catch (e) {
      Logger.debug('calendar sync failed: $e');
      return 0;
    }
  }

  /// Recent inbox subjects → Brain activity (context for the assistant).
  Future<int> syncGmail({int maxResults = 20}) async {
    final headers = await _headers();
    if (headers == null) return 0;
    try {
      final list = await http.get(
          Uri.parse('https://gmail.googleapis.com/gmail/v1/users/me/messages'
              '?maxResults=$maxResults&labelIds=INBOX'),
          headers: headers).timeout(const Duration(seconds: 15));
      if (list.statusCode != 200) return 0;
      final msgs = (jsonDecode(list.body)['messages'] as List?) ?? const [];
      final events = <Map<String, dynamic>>[];
      for (final m in msgs.take(10)) {
        if (m is! Map) continue;
        final msg = await http.get(
            Uri.parse('https://gmail.googleapis.com/gmail/v1/users/me/messages/${m['id']}'
                '?format=metadata&metadataHeaders=Subject&metadataHeaders=From&metadataHeaders=Date'),
            headers: headers).timeout(const Duration(seconds: 10));
        if (msg.statusCode != 200) continue;
        final body = jsonDecode(msg.body) as Map;
        final hdrs = <String, String>{
          for (final h in (body['payload']?['headers'] as List? ?? const []))
            if (h is Map) '${h['name']}': '${h['value']}',
        };
        events.add({
          'ts': hdrs['Date'] ?? DateTime.now().toUtc().toIso8601String(),
          'device': 'phone', 'kind': 'digital',
          'label': 'Mail: ${hdrs['Subject'] ?? '(no subject)'}',
          'detail': 'from ${hdrs['From'] ?? ''}',
        });
      }
      return await _postActivity(events);
    } catch (e) {
      Logger.debug('gmail sync failed: $e');
      return 0;
    }
  }

  Future<int> _postActivity(List<Map<String, dynamic>> events) async {
    if (events.isEmpty) return 0;
    try {
      final resp = await http.post(
          Uri.parse('${Env.apiBaseUrl}v1/activity'),
          headers: {
            'Content-Type': 'application/json',
            ...await getAuthHeader(),
          },
          body: jsonEncode({'events': events})).timeout(const Duration(seconds: 15));
      if (resp.statusCode == 200) {
        return (jsonDecode(resp.body)['stored'] as num?)?.toInt() ?? events.length;
      }
      Logger.debug('activity post: ${resp.statusCode}');
    } catch (e) {
      Logger.debug('activity post failed: $e');
    }
    return 0;
  }
}
