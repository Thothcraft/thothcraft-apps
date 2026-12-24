/// Cross-app device presence — Dart mirror of the desktop renderer's
/// `lib/presence.ts`. Merges four Brain sources into one list so the
/// fleet pill/sheet can show app instances (mac / linux / windows /
/// other phones) alongside the IoT fleet:
///
///   /v1/devices              registered IoT devices + the brain itself
///   /v2/files/endpoints      app instances publishing a LAN file server
///                            (each is probed — a live reply is a stronger
///                            online signal than updated_at)
///   /v1/local/timeline       device names seen producing observations
///   /v1/local/compute-link   brainlink's BLE observer (thoth advertisers)
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';

enum PresenceKind { app, iot, extension }

class PresenceDevice {
  PresenceDevice({
    required this.name,
    required this.kind,
    required this.online,
    this.id,
    this.platform,
    this.endpoint,
    this.observedOnly = false,
    this.via,
    this.activity,
    this.lastSeen,
  });

  final String name;
  final PresenceKind kind;
  bool online;
  final String? id;
  final String? platform;
  String? endpoint;
  final bool observedOnly;
  final String? via;
  String? activity;
  String? lastSeen;
}

final RegExp _extensionHints = RegExp(r'extension|extension-|browser-companion', caseSensitive: false);

/// CSI boards are infrastructure, not a device the user interacts with.
final RegExp _infraHints = RegExp(r'esp32|esp-|csi', caseSensitive: false);

Uri _u(String path) => Uri.parse(Env.apiBaseUrl ?? '').resolve(path);

Future<http.Response?> _get(String path) async {
  try {
    final res = await makeApiCall(
      url: _u(path).toString(),
      headers: const {},
      method: 'GET',
      body: '',
      signOutOn401: false,
    );
    if (res?.statusCode == 200) return res;
  } catch (_) {}
  return null;
}

/// Any HTTP response (even 404/401) means the file server is reachable.
Future<bool> _probeEndpoint(String url, String? token) async {
  try {
    final res = await http
        .get(Uri.parse('${url.replaceAll(RegExp(r'/+$'), '')}/'),
            headers: token != null ? {'Authorization': 'Bearer $token'} : null)
        .timeout(const Duration(seconds: 4));
    return res.statusCode > 0;
  } catch (_) {
    return false;
  }
}

/// Merge Brain presence sources into one list. Never throws — returns an
/// empty list when the brain is unreachable.
Future<List<PresenceDevice>> fetchPresence() async {
  final results = await Future.wait([
    _get('/v1/devices'),
    _get('/v2/files/endpoints'),
    _get('/v1/local/timeline?minutes=15'),
    _get('/v1/local/compute-link'),
  ]);

  final devices = <String, dynamic>{};
  final endpoints = <Map<String, dynamic>>[];
  final minutes = <dynamic>[];
  Map<String, dynamic> link = const {};

  try {
    devices.addAll((jsonDecode(results[0]?.body ?? '{}') as Map).cast<String, dynamic>());
  } catch (_) {}
  try {
    final eps = (jsonDecode(results[1]?.body ?? '{}') as Map)['endpoints'];
    if (eps is List) endpoints.addAll(eps.whereType<Map>().map((e) => e.cast<String, dynamic>()));
  } catch (_) {}
  try {
    final m = (jsonDecode(results[2]?.body ?? '{}') as Map)['minutes'];
    if (m is List) minutes.addAll(m);
  } catch (_) {}
  try {
    link = (jsonDecode(results[3]?.body ?? '{}') as Map).cast<String, dynamic>();
  } catch (_) {}

  if (devices.isEmpty && endpoints.isEmpty && minutes.isEmpty && link.isEmpty) return [];

  // Freshest label per device name from the timeline.
  final lastEvent = <String, String>{};
  final recentActivity = <String, String>{};
  for (final minute in minutes) {
    final obs = (minute as Map)['observations'];
    if (obs is! List) continue;
    for (final o in obs) {
      final ob = (o as Map).cast<String, dynamic>();
      if (ob['kind'] == 'note.pin') continue;
      final device = ob['device'];
      if (device is! String || device.isEmpty) continue;
      final ts = DateTime.tryParse('${ob['ts'] ?? ''}')?.millisecondsSinceEpoch ?? 0;
      final prev = DateTime.tryParse(lastEvent[device] ?? '')?.millisecondsSinceEpoch ?? -1;
      if (!recentActivity.containsKey(device) || ts > prev) {
        if (ob['ts'] != null) lastEvent[device] = '${ob['ts']}';
        recentActivity[device] = '${ob['label'] ?? 'active'}';
      }
    }
  }

  final seen = <String>{};
  final out = <PresenceDevice>[];

  void push(PresenceDevice d) {
    final key = d.name.toLowerCase();
    final prev = out.where((x) => x.name.toLowerCase() == key && (d.id == null || x.id == d.id)).firstOrNull;
    if (prev != null) {
      prev.endpoint ??= d.endpoint;
      prev.online = prev.online || d.online;
      prev.activity ??= d.activity;
      prev.lastSeen ??= d.lastSeen;
      return;
    }
    seen.add(key);
    out.add(d);
  }

  // Registered devices (brain + IoT). Their online flag is authoritative.
  for (final raw in (devices['devices'] as List? ?? const [])) {
    final d = (raw as Map).cast<String, dynamic>();
    final name = '${d['name'] ?? 'unknown'}';
    if (_infraHints.hasMatch(name)) continue;
    push(PresenceDevice(
      name: name,
      id: d['id']?.toString(),
      platform: d['platform']?.toString(),
      kind: _extensionHints.hasMatch(name) ? PresenceKind.extension : PresenceKind.iot,
      online: d['online'] == true,
      activity: recentActivity[name],
      lastSeen: d['last_seen']?.toString(),
    ));
  }

  // File-server endpoints — each is an app instance on a machine. Probe live.
  final probes = await Future.wait(endpoints.map((e) {
    final url = e['url'];
    return url is String ? _probeEndpoint(url, e['token']?.toString()) : Future.value(false);
  }));
  for (var i = 0; i < endpoints.length; i++) {
    final e = endpoints[i];
    final name = '${e['label'] ?? e['name'] ?? 'device'}';
    push(PresenceDevice(
      name: name,
      kind: PresenceKind.app,
      endpoint: e['name']?.toString(),
      online: probes[i],
      activity: recentActivity[name],
      lastSeen: e['updated_at']?.toString(),
    ));
  }

  // brainlink's BLE observer — the linked sense node plus thoth advertisers.
  final sense = (link['sense'] as Map?)?.cast<String, dynamic>();
  if (sense != null && sense['linked'] == true && sense['name'] != null) {
    final name = '${sense['name']}';
    push(PresenceDevice(
      name: name,
      id: sense['device_id']?.toString(),
      kind: PresenceKind.iot,
      online: true,
      activity: recentActivity[name],
      via: 'brainlink',
    ));
  }
  for (final raw in (link['seen'] as List? ?? const [])) {
    final s = (raw as Map).cast<String, dynamic>();
    final name = s['name'];
    if (name is! String || name.isEmpty || _infraHints.hasMatch(name)) continue;
    final fresh = (s['age_s'] as num? ?? 9e9) < 120;
    push(PresenceDevice(
      name: name,
      kind: PresenceKind.iot,
      online: fresh,
      observedOnly: !fresh,
      activity: recentActivity[name] ?? (fresh ? 'BLE nearby ${s['rssi'] ?? '?'}dBm' : null),
      lastSeen: s['last_seen'] != null
          ? DateTime.fromMillisecondsSinceEpoch(((s['last_seen'] as num) * 1000).round(), isUtc: true)
              .toIso8601String()
          : null,
      via: 'brainlink',
    ));
  }

  // Timeline devices not claimed by either API (phones posting activity,
  // wearables relayed through a host, browser extensions, etc.). A fresh
  // observation is itself an online signal; 'Edge Brain' is additionally the
  // box serving this response, so its row must not sit permanently offline.
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  for (final entry in recentActivity.entries) {
    if (seen.contains(entry.key.toLowerCase()) || _infraHints.hasMatch(entry.key)) continue;
    final ts = DateTime.tryParse(lastEvent[entry.key] ?? '')?.millisecondsSinceEpoch ?? 0;
    final fresh = ts > 0 && nowMs - ts < 20 * 60 * 1000;
    final brainOnline = RegExp(r'brain', caseSensitive: false).hasMatch(entry.key) && minutes.isNotEmpty;
    push(PresenceDevice(
      name: entry.key,
      kind: _extensionHints.hasMatch(entry.key) ? PresenceKind.extension : PresenceKind.iot,
      online: fresh || brainOnline,
      observedOnly: !(fresh || brainOnline),
      lastSeen: lastEvent[entry.key],
      activity: entry.value,
    ));
  }

  return out;
}
