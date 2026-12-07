/// Files — one browser across every device and store.
///
/// Sources: this phone's app files, room1's sandboxed roots (shared /
/// task files / captures / the Google Drive mount), the desktop's LAN
/// file server (registered with Brain `/v2/files/endpoints`), and the
/// cloud upload store. Files stay where they live; copy/move streams
/// through the phone between any pair, and "Send to task" drops a file
/// into a room1 task's inputs/ for codex.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/thoth/files_client.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';

class _Source {
  _Source(this.source);
  final FileSource source;
  List<FileRoot>? roots;
}

class FilesPage extends StatefulWidget {
  const FilesPage({super.key});

  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  final List<_Source> _sources = [];
  int _srcIndex = 0;
  String _rootId = '';
  String _path = '';
  List<FileEntry> _entries = const [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  FileSource get _src => _sources[_srcIndex].source;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _discover());
  }

  Future<void> _discover() async {
    final sources = <_Source>[_Source(PhoneFileSource())];
    final room = context.read<RoomProvider>();
    if (room.isConfigured && room.connected) {
      sources.add(_Source(LanFileSource(
          id: 'room1', name: 'Room1', base: room.baseUrl, token: room.token, apiPrefix: '/api/v1')));
    }
    // Desktop + any other node that registered a LAN file server.
    try {
      final resp = await makeApiCall(
          url: '${Env.apiBaseUrl}v2/files/endpoints',
          headers: const {},
          method: 'GET',
          body: '',
          signOutOn401: false);
      if (resp != null && resp.statusCode == 200) {
        for (final e in (jsonDecode(resp.body)['endpoints'] as List? ?? const []).whereType<Map>()) {
          sources.add(_Source(LanFileSource(
              id: '${e['name']}',
              name: '${e['label'] ?? e['name']}',
              base: '${e['url']}',
              token: '${e['token'] ?? ''}',
              apiPrefix: '',
              relayBase: '${Env.apiBaseUrl}v2/files/proxy/${e['name']}')));
        }
      }
    } catch (_) {}
    sources.add(_Source(CloudFileSource()));
    if (!mounted) return;
    setState(() {
      _sources
        ..clear()
        ..addAll(sources);
    });
    await _selectSource(0);
  }

  Future<void> _selectSource(int i) async {
    setState(() {
      _srcIndex = i;
      _path = '';
      _loading = true;
      _error = null;
    });
    try {
      _sources[i].roots ??= await _sources[i].source.roots();
      final roots = _sources[i].roots!;
      _rootId = roots.isNotEmpty ? roots.first.id : '';
      await _refresh();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await _src.list(_rootId, _path);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  String _join(String name) => _path.isEmpty ? name : '$_path/$name';

  Future<List<int>> _readEntry(FileEntry e) =>
      _src.read(_rootId, e.ref != null && _src is CloudFileSource ? e.ref! : _join(e.name));

  Future<void> _saveToPhone(FileEntry e) async {
    final data = await _readEntry(e);
    final phone = PhoneFileSource();
    await phone.write('docs', 'Downloads/${e.name}', data);
    _toast('Saved to This phone → Downloads/${e.name}');
  }

  Future<void> _share(FileEntry e) async {
    final data = await _readEntry(e);
    final tmp = await Directory.systemTemp.createTemp('thoth_');
    final f = File('${tmp.path}/${e.name}');
    await f.writeAsBytes(data);
    await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], subject: e.name));
  }

  Future<void> _copyTo(FileEntry e, {required bool move}) async {
    final dest = await _pickDestination();
    if (dest == null) return;
    final (source, root) = dest;
    setState(() => _busy = true);
    try {
      final data = await _readEntry(e);
      final rel = e.ref != null && _src is CloudFileSource ? e.name : _join(e.name);
      await source.write(root, rel.split('/').last, data);
      if (move) await _src.delete(_rootId, rel);
      _toast('${move ? 'Moved' : 'Copied'} to ${source.name}');
      await _refresh();
    } catch (err) {
      _toast('$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<(FileSource, String)?> _pickDestination() async {
    return showModalBottomSheet<(FileSource, String)>(
      context: context,
      backgroundColor: OmiColors.surface1,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(OmiSpacing.md),
            child: Text('Copy to…', style: OmiType.title3),
          ),
          for (var i = 0; i < _sources.length; i++)
            for (final r in (_sources[i].roots ?? const <FileRoot>[]))
              if (!r.readOnly)
                ListTile(
                  leading: Icon(Icons.folder_outlined, color: OmiColors.textPrimary),
                  title: Text('${_sources[i].source.name} · ${r.name}', style: OmiType.body),
                  onTap: () => Navigator.pop(ctx, (_sources[i].source, r.id)),
                ),
          const SizedBox(height: OmiSpacing.sm),
        ]),
      ),
    );
  }

  Future<void> _sendToTask(FileEntry e) async {
    final room = context.read<RoomProvider>();
    if (!room.connected) {
      _toast('Room1 is not connected');
      return;
    }
    List<dynamic> tasks;
    try {
      tasks = await room.client.listTasks();
    } catch (err) {
      _toast('$err');
      return;
    }
    if (!mounted) return;
    final task = await showModalBottomSheet<Map>(
      context: context,
      backgroundColor: OmiColors.surface1,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: const EdgeInsets.all(OmiSpacing.md), child: Text('Send to task', style: OmiType.title3)),
          if (tasks.isEmpty)
            Padding(
                padding: const EdgeInsets.all(OmiSpacing.md),
                child: Text('No tasks on Room1 yet', style: OmiType.body)),
          for (final t in tasks.whereType<Map>())
            ListTile(
              leading: Icon(Icons.task_alt, color: OmiColors.textPrimary),
              title: Text('${t['title'] ?? t['id']}', style: OmiType.body),
              onTap: () => Navigator.pop(ctx, t),
            ),
          const SizedBox(height: OmiSpacing.sm),
        ]),
      ),
    );
    if (task == null) return;
    setState(() => _busy = true);
    try {
      final data = await _readEntry(e);
      await room.client.taskUploadInput('${task['id']}', e.name, data);
      _toast('Sent to ${task['title'] ?? task['id']} → inputs/${e.name}');
    } catch (err) {
      _toast('$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(FileEntry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${e.name}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await _src.delete(_rootId, _join(e.name), recursive: e.dir);
      await _refresh();
    } catch (err) {
      _toast('$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mkdir() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New folder'),
        content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(hintText: 'name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Create')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    setState(() => _busy = true);
    try {
      await _src.mkdir(_rootId, _join(name));
      await _refresh();
    } catch (err) {
      _toast('$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _upload() async {
    final picked = await FilePicker.platform.pickFiles(withData: true);
    final f = picked?.files.first;
    if (f == null || f.bytes == null) return;
    setState(() => _busy = true);
    try {
      await _src.write(_rootId, _join(f.name), f.bytes!);
      _toast('Uploaded ${f.name}');
      await _refresh();
    } catch (err) {
      _toast('$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));
  }

  void _actions(FileEntry e) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: OmiColors.surface1,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(OmiSpacing.md),
            child: Text(e.name, style: OmiType.title3, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          for (final (icon, label, fn) in <(IconData, String, Future<void> Function())>[
            (Icons.save_alt, 'Save to phone', () => _saveToPhone(e)),
            (Icons.share_outlined, 'Share', () => _share(e)),
            (Icons.copy_outlined, 'Copy to…', () => _copyTo(e, move: false)),
            (Icons.drive_file_move_outlined, 'Move to…', () => _copyTo(e, move: true)),
            (Icons.task_alt, 'Send to Room1 task', () => _sendToTask(e)),
            (Icons.delete_outline, 'Delete', () => _delete(e)),
          ])
            ListTile(
              leading: Icon(icon, color: label == 'Delete' ? OmiColors.danger : OmiColors.textPrimary),
              title: Text(label, style: OmiType.body.copyWith(color: label == 'Delete' ? OmiColors.danger : null)),
              onTap: () {
                Navigator.pop(ctx);
                unawaited(fn());
              },
            ),
          const SizedBox(height: OmiSpacing.sm),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final roots = _sources.isNotEmpty ? _sources[_srcIndex].roots : null;
    final crumbs = _path.isEmpty ? const <String>[] : _path.split('/');
    return Scaffold(
      appBar: AppBar(
        title: const Text('Files'),
        actions: [
          IconButton(
              key: const Key('files_upload'), icon: const Icon(Icons.upload_file), onPressed: _busy ? null : _upload),
          IconButton(
              key: const Key('files_mkdir'),
              icon: const Icon(Icons.create_new_folder_outlined),
              onPressed: _busy ? null : _mkdir),
          IconButton(key: const Key('files_refresh'), icon: const Icon(Icons.refresh), onPressed: _refresh),
        ],
      ),
      body: Column(children: [
        if (_sources.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.sm),
              children: [
                for (var i = 0; i < _sources.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: OmiSpacing.xs),
                    child: ChoiceChip(
                      key: Key('files_src_${_sources[i].source.id}'),
                      label: Text(_sources[i].source.name),
                      selected: i == _srcIndex,
                      onSelected: (_) => _selectSource(i),
                    ),
                  ),
              ],
            ),
          ),
        if (roots != null && roots.length > 1)
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.sm),
              children: [
                for (final r in roots)
                  Padding(
                    padding: const EdgeInsets.only(right: OmiSpacing.xs),
                    child: FilterChip(
                      label: Text(r.name),
                      selected: r.id == _rootId,
                      onSelected: r.mounted
                          ? (_) {
                              setState(() {
                                _rootId = r.id;
                                _path = '';
                              });
                              _refresh();
                            }
                          : null,
                    ),
                  ),
              ],
            ),
          ),
        if (crumbs.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.md, vertical: 4),
            child: Row(children: [
              GestureDetector(
                onTap: () {
                  setState(() => _path = '');
                  _refresh();
                },
                child: Icon(Icons.home_outlined, size: 18, color: OmiColors.textSecondary),
              ),
              for (var i = 0; i < crumbs.length; i++)
                GestureDetector(
                  onTap: () {
                    setState(() => _path = crumbs.sublist(0, i + 1).join('/'));
                    _refresh();
                  },
                  child: Text(' / ${crumbs[i]}', style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                ),
            ]),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(OmiSpacing.lg),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Text(_error!, style: OmiType.body.copyWith(color: OmiColors.textSecondary),
                              textAlign: TextAlign.center),
                          const SizedBox(height: OmiSpacing.sm),
                          TextButton(onPressed: _refresh, child: const Text('Retry')),
                        ]),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _refresh,
                      child: ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          if (_busy) const LinearProgressIndicator(),
                          if (_entries.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(48),
                              child: Text('Empty folder',
                                  textAlign: TextAlign.center,
                                  style: OmiType.body.copyWith(color: OmiColors.textSecondary)),
                            ),
                          for (final e in _entries)
                            ListTile(
                              leading: Icon(e.dir ? Icons.folder_outlined : _iconFor(e.name),
                                  color: OmiColors.textPrimary),
                              title: Text(e.name, style: OmiType.body, maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: e.dir
                                  ? null
                                  : Text('${_fmtSize(e.size)} · ${_fmtTime(e.mtime)}',
                                      style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                              trailing: e.dir ? null : Icon(Icons.more_vert, color: OmiColors.textSecondary),
                              onTap: e.dir
                                  ? () {
                                      setState(() => _path = _join(e.name));
                                      _refresh();
                                    }
                                  : () => _actions(e),
                            ),
                        ],
                      ),
                    ),
        ),
      ]),
    );
  }
}

IconData _iconFor(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return switch (ext) {
    'jpg' || 'jpeg' || 'png' || 'gif' || 'webp' => Icons.image_outlined,
    'mp4' || 'mov' || 'mkv' || 'webm' => Icons.videocam_outlined,
    'mp3' || 'wav' || 'opus' || 'ogg' || 'm4a' => Icons.audio_file_outlined,
    'pdf' => Icons.picture_as_pdf_outlined,
    'zip' || 'tar' || 'gz' || '7z' => Icons.folder_zip_outlined,
    'txt' || 'md' || 'log' || 'json' || 'csv' => Icons.description_outlined,
    _ => Icons.insert_drive_file_outlined,
  };
}

String _fmtSize(int bytes) {
  if (bytes < 1024) return '${bytes}B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)}KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / 1024 / 1024).toStringAsFixed(1)}MB';
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(1)}GB';
}

String _fmtTime(int epoch) {
  if (epoch == 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
