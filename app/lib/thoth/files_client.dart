/// Browse-all file sources for the Files page.
///
/// Every source exposes the same surface: named roots → directory
/// listings → read/write/mkdir/delete. Sources:
///
/// - **LAN sources** (room1, desktop) — the room1 `/api/v1/files*` route
///   shape; the desktop file server mirrors it without the `/api/v1`
///   prefix (single `shared` root). Reached directly on the LAN.
/// - **This phone** — the app's documents directory via dart:io.
/// - **Cloud** — Brain `/api/file/*` (flat list of uploaded files).
///
/// Copy/move between any two sources is phone-mediated: read bytes from
/// the origin, write to the destination.
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';

class FileRoot {
  const FileRoot({required this.id, required this.name, this.mounted = true, this.readOnly = false});
  final String id;
  final String name;
  final bool mounted;
  final bool readOnly;
}

class FileEntry {
  const FileEntry({required this.name, required this.dir, this.size = 0, this.mtime = 0, this.ref});
  final String name;
  final bool dir;
  final int size;
  final int mtime;
  final String? ref; // opaque id (cloud file_id) when the store has no paths
}

class FileSourceException implements Exception {
  FileSourceException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class FileSource {
  String get id;
  String get name;
  bool get writable => true;

  Future<List<FileRoot>> roots();
  Future<List<FileEntry>> list(String root, String path);
  Future<List<int>> read(String root, String path);
  Future<void> write(String root, String path, List<int> data);
  Future<void> mkdir(String root, String path);
  Future<void> delete(String root, String path, {bool recursive = false});
}

/// room1 (`apiPrefix=/api/v1`) and the desktop file server (`apiPrefix=''`).
class LanFileSource extends FileSource {
  LanFileSource(
      {required this.id,
      required this.name,
      required this.base,
      required this.token,
      this.apiPrefix = '/api/v1',
      this.relayBase});

  @override
  final String id;
  @override
  final String name;
  String base; // http://host:port
  final String token;
  final String apiPrefix;

  /// Hub-relay URL (brain /v2/files/proxy/<name>) used when the LAN address
  /// is unreachable — remote access across networks without extra setup.
  final String? relayBase;
  bool _relayed = false;

  Uri _uri(String path, [Map<String, String>? q]) => Uri.parse('$base$apiPrefix$path').replace(queryParameters: q);

  Future<void> _maybeRelay(Object error) async {
    if (!_relayed && relayBase != null) {
      _relayed = true;
      base = relayBase!;
    }
  }
  Map<String, String> get _h => {if (token.isNotEmpty) 'Authorization': 'Bearer $token'};

  @override
  Future<List<FileRoot>> roots() async {
    late http.Response r;
    try {
      r = await http.get(_uri('/files/roots'), headers: _h).timeout(const Duration(seconds: 8));
    } catch (e) {
      await _maybeRelay(e);
      if (!_relayed) rethrow;
      r = await http.get(_uri('/files/roots'), headers: _h).timeout(const Duration(seconds: 8));
    }
    if (r.statusCode != 200) throw FileSourceException('roots: ${r.statusCode}');
    return [
      for (final e in (jsonDecode(r.body)['roots'] as List? ?? const []))
        FileRoot(
          id: '${e['id']}',
          name: '${e['name'] ?? e['id']}',
          mounted: e['mounted'] != false,
          readOnly: e['read_only'] == true,
        )
    ];
  }

  @override
  Future<List<FileEntry>> list(String root, String path) async {
    final r =
        await http.get(_uri('/files', {'root': root, 'path': path}), headers: _h).timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw FileSourceException('list: ${r.statusCode}');
    return [
      for (final e in (jsonDecode(r.body)['entries'] as List? ?? const []))
        FileEntry(
          name: '${e['name']}',
          dir: e['dir'] == true,
          size: (e['size'] as num?)?.toInt() ?? 0,
          mtime: (e['mtime'] as num?)?.toInt() ?? 0,
        )
    ];
  }

  @override
  Future<List<int>> read(String root, String path) async {
    final r = await http
        .get(_uri('/files/read', {'root': root, 'path': path}), headers: _h)
        .timeout(const Duration(seconds: 60));
    if (r.statusCode != 200) throw FileSourceException('read: ${r.statusCode}');
    return r.bodyBytes;
  }

  @override
  Future<void> write(String root, String path, List<int> data) async {
    final r = await http
        .put(_uri('/files/write', {'root': root, 'path': path}),
            headers: {..._h, 'Content-Type': 'application/octet-stream'}, body: data)
        .timeout(const Duration(seconds: 120));
    if (r.statusCode != 200) throw FileSourceException('write: ${r.statusCode}');
  }

  @override
  Future<void> mkdir(String root, String path) async {
    final r = await http
        .post(_uri('/files/mkdir'),
            headers: {..._h, 'Content-Type': 'application/json'}, body: jsonEncode({'root': root, 'path': path}))
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw FileSourceException('mkdir: ${r.statusCode}');
  }

  @override
  Future<void> delete(String root, String path, {bool recursive = false}) async {
    final r = await http
        .delete(_uri('/files', {'root': root, 'path': path, if (recursive) 'recursive': '1'}), headers: _h)
        .timeout(const Duration(seconds: 30));
    if (r.statusCode != 200) throw FileSourceException('delete: ${r.statusCode}');
  }
}

/// The phone's own app documents — recordings, exports, anything the app
/// or the user dropped here.
class PhoneFileSource extends FileSource {
  @override
  String get id => 'phone';
  @override
  String get name => 'This phone';

  Future<Directory> _root() async => getApplicationDocumentsDirectory();

  /// Lexical resolve inside the documents dir — escapes are rejected.
  Future<String> absPath(String rel) async {
    final base = (await _root()).path;
    final target = p.normalize(p.join(base, rel));
    if (target != base && !p.isWithin(base, target)) {
      throw FileSourceException('path escapes root');
    }
    return target;
  }

  @override
  Future<List<FileRoot>> roots() async => const [FileRoot(id: 'docs', name: 'App files')];

  @override
  Future<List<FileEntry>> list(String root, String path) async {
    final dir = Directory(await absPath(path));
    if (!await dir.exists()) throw FileSourceException('not found');
    final out = <FileEntry>[];
    await for (final e in dir.list(followLinks: false)) {
      try {
        final st = await e.stat();
        out.add(FileEntry(
          name: e.path.split(Platform.pathSeparator).last,
          dir: st.type == FileSystemEntityType.directory,
          size: st.size,
          mtime: st.modified.millisecondsSinceEpoch ~/ 1000,
        ));
      } catch (_) {}
    }
    out.sort((a, b) => a.dir == b.dir ? a.name.compareTo(b.name) : (a.dir ? -1 : 1));
    return out;
  }

  @override
  Future<List<int>> read(String root, String path) async => File(await absPath(path)).readAsBytes();

  @override
  Future<void> write(String root, String path, List<int> data) async {
    final f = File(await absPath(path));
    await f.parent.create(recursive: true);
    await f.writeAsBytes(data);
  }

  @override
  Future<void> mkdir(String root, String path) async => Directory(await absPath(path)).create(recursive: true);

  @override
  Future<void> delete(String root, String path, {bool recursive = false}) async {
    final t = await absPath(path);
    if (await Directory(t).exists()) {
      await Directory(t).delete(recursive: recursive);
    } else {
      await File(t).delete();
    }
  }
}

/// Brain's uploaded-file store — flat (no folders), shown as a single
/// root. Upload goes through the simple JSON endpoint (base64).
class CloudFileSource extends FileSource {
  @override
  String get id => 'cloud';
  @override
  String get name => 'Cloud';

  String get _base => '${Env.apiBaseUrl}api/file';

  @override
  Future<List<FileRoot>> roots() async => const [FileRoot(id: 'files', name: 'Uploaded files')];

  @override
  Future<List<FileEntry>> list(String root, String path) async {
    final resp = await makeApiCall(
        url: '$_base/files?limit=200', headers: const {}, method: 'GET', body: '', signOutOn401: false);
    if (resp == null || resp.statusCode != 200) throw FileSourceException('list: ${resp?.statusCode}');
    final rows = (jsonDecode(resp.body)['files'] as List? ?? const []);
    return [
      for (final e in rows.whereType<Map>())
        FileEntry(
          name: _clean('${e['filename']}'),
          dir: false,
          size: (e['size'] as num?)?.toInt() ?? 0,
          mtime: (DateTime.tryParse('${e['uploaded_at'] ?? ''}')?.millisecondsSinceEpoch ?? 0) ~/ 1000,
          ref: '${e['file_id'] ?? e['fileId']}',
        )
    ];
  }

  // Cloud names are stored as file_<device>_<ts>_<orig> — show the tail.
  static String _clean(String name) {
    final parts = name.split('_');
    return parts.length > 3 ? parts.sublist(3).join('_') : name;
  }

  @override
  Future<List<int>> read(String root, String path) async {
    final resp = await makeApiCall(
        url: '$_base/$path?download=false', headers: const {}, method: 'GET', body: '', signOutOn401: false);
    if (resp == null || resp.statusCode != 200) throw FileSourceException('read: ${resp?.statusCode}');
    return resp.bodyBytes;
  }

  @override
  Future<void> write(String root, String path, List<int> data) async {
    final name = path.split('/').last;
    final resp = await makeApiCall(
        url: '$_base/upload',
        headers: const {},
        method: 'POST',
        body: jsonEncode({'filename': name, 'content': base64Encode(data), 'is_base64': true}),
        signOutOn401: false);
    if (resp == null || resp.statusCode != 200) throw FileSourceException('upload: ${resp?.statusCode}');
  }

  @override
  Future<void> mkdir(String root, String path) async =>
      throw FileSourceException('cloud storage has no folders');

  @override
  Future<void> delete(String root, String path, {bool recursive = false}) async =>
      throw FileSourceException('cloud delete not supported');
}
