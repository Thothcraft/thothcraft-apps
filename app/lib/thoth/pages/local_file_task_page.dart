/// Runs file-assisted agent tasks on the local Brain. Tasks are
/// fire-and-forget: the server returns a task_id, the agent (codex with
/// tools) works in ~/Thothcraft/tasks/<id>/, and this page polls /status
/// for a live activity line — same card visible from every client.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/thoth/files_client.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

class LocalFileTaskPage extends StatefulWidget {
  const LocalFileTaskPage({super.key});

  @override
  State<LocalFileTaskPage> createState() => _LocalFileTaskPageState();
}

class _Input {
  const _Input({required this.name, this.text = '', this.path = ''});
  final String name;
  final String text;
  final String path;
  String get display =>
      path.isNotEmpty ? '$name  ($path)' : (text.isNotEmpty ? '$name  (uploaded)' : '$name  (find on brain)');
}

class _LocalFileTaskPageState extends State<LocalFileTaskPage> {
  final _prompt = TextEditingController();
  final _inputs = <_Input>[];
  late Future<List<FileSource>> _sources;
  List<Map<String, dynamic>> _tasks = const [];
  String? _runningId;
  String _activity = '';
  String? _error;
  Timer? _poll;

  Uri get _base => Uri.parse(Env.apiBaseUrl ?? '');

  @override
  void initState() {
    super.initState();
    _sources = _fileSources(context.read<RoomProvider>());
    _refresh();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final r = await makeApiCall(
          url: _base.resolve('/v1/local-tasks').toString(), method: 'GET', headers: const {}, body: '', signOutOn401: false);
      if (r?.statusCode == 200 && mounted) {
        setState(() => _tasks = (jsonDecode(r!.body)['tasks'] as List).whereType<Map<String, dynamic>>().toList());
      }
    } catch (_) {}
  }

  Future<void> _pickDeviceFile() async {
    try {
      final sources = await _sources;
      if (!mounted) return;
      final choice = await showDialog<_Location>(
        context: context,
        builder: (_) => _SourcePicker(sources: sources),
      );
      if (choice == null || !mounted) return;
      if (choice.size > 50000) throw FileSourceException('Choose a text file up to 50 KB.');
      final bytes = await choice.source.read(choice.root.id, choice.path);
      final data = utf8.decode(bytes);
      setState(() => _inputs.add(_Input(name: p.posix.basename(choice.path), text: data)));
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _pickPhoneFile() async {
    try {
      final result = await FilePicker.platform.pickFiles();
      final file = result?.files.single;
      if (file?.path == null) return;
      if (file!.size > 50000) throw FileSourceException('Choose a text file up to 50 KB.');
      final data = utf8.decode(await File(file.path!).readAsBytes());
      setState(() => _inputs.add(_Input(name: file.name, text: data)));
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _addBrainFile() async {
    final name = TextEditingController();
    final path = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('File on the edge brain'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: name,
              decoration: const InputDecoration(
                  labelText: 'File name', hintText: 'paper.pdf — the agent locates it')),
          TextField(
              controller: path,
              decoration: const InputDecoration(
                  labelText: 'Full host path (optional)', hintText: '/home/gad/Downloads/paper.pdf')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    setState(() => _inputs.add(_Input(name: name.text.trim(), path: path.text.trim())));
  }

  Future<void> _run() async {
    final prompt = _prompt.text.trim();
    if (prompt.isEmpty) {
      setState(() => _error = 'Enter a task prompt.');
      return;
    }
    setState(() {
      _error = null;
      _runningId = '';
      _activity = 'starting…';
    });
    try {
      final response = await makeApiCall(
        url: _base.resolve('/v1/local-tasks/run').toString(),
        method: 'POST',
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'prompt': prompt,
          'inputs': [
            for (final i in _inputs)
              { 'name': i.name, if (i.text.isNotEmpty) 'text': i.text, if (i.path.isNotEmpty) 'path': i.path }
          ],
        }),
        timeout: const Duration(seconds: 30),
        retries: 0,
        retryServerErrors: false,
        signOutOn401: false,
      );
      if (response == null) throw FileSourceException('The local Brain did not respond.');
      final body = jsonDecode(response.body) as Map;
      if (response.statusCode != 200) throw FileSourceException('${body['detail'] ?? 'Local model unavailable'}');
      _runningId = '${body['task_id']}';
      _refresh();
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 4), (_) => _pollStatus());
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _pollStatus() async {
    final id = _runningId;
    if (id == null || id.isEmpty) return;
    try {
      final r = await makeApiCall(
          url: _base.resolve('/v1/local-tasks/$id/status').toString(),
          method: 'GET', headers: const {}, body: '', signOutOn401: false);
      if (r?.statusCode != 200 || !mounted) return;
      final st = jsonDecode(r!.body) as Map;
      setState(() => _activity = '${st['activity'] ?? ''}');
      if (st['state'] == 'done' || st['state'] == 'failed') {
        _poll?.cancel();
        _runningId = null;
        _refresh();
      }
    } catch (_) {}
  }

  Future<void> _openTask(Map<String, dynamic> task) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => _TaskDetail(task: task, base: _base),
    );
  }

  Widget _stateChip(String state) {
    final (label, color) = switch (state) {
      'done' => ('done', Colors.green),
      'failed' => ('failed', Colors.red),
      'running' => ('running', Colors.orange),
      _ => (state, Colors.grey),
    };
    return Chip(label: Text(label, style: const TextStyle(fontSize: 12)), side: BorderSide(color: color));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Edge tasks'), actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh),
        ]),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
                controller: _prompt,
                enabled: _runningId == null,
                maxLines: 4,
                decoration: const InputDecoration(
                    labelText: 'Task prompt',
                    hintText: 'e.g. find a figure in the attached paper and reproduce it')),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              OutlinedButton.icon(
                  onPressed: _runningId != null ? null : _addBrainFile,
                  icon: const Icon(Icons.dns_outlined),
                  label: const Text('Brain file')),
              OutlinedButton.icon(
                  onPressed: _runningId != null ? null : _pickDeviceFile,
                  icon: const Icon(Icons.devices_other),
                  label: const Text('Device file')),
              OutlinedButton.icon(
                  onPressed: _runningId != null ? null : _pickPhoneFile,
                  icon: const Icon(Icons.smartphone),
                  label: const Text('Phone file')),
            ]),
            for (final input in _inputs)
              ListTile(
                dense: true,
                leading: const Icon(Icons.attach_file),
                title: Text(input.display),
                trailing: IconButton(
                  onPressed: _runningId != null ? null : () => setState(() => _inputs.remove(input)),
                  icon: const Icon(Icons.close),
                ),
              ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _runningId != null ? null : _run,
              child: Text(_runningId != null ? 'Running…' : 'Run on edge brain'),
            ),
            if (_runningId != null) ...[
              const SizedBox(height: 8),
              Row(children: [
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Expanded(child: Text(_activity, maxLines: 2, overflow: TextOverflow.ellipsis)),
              ]),
            ],
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const Divider(height: 32),
            Text('Tasks', style: Theme.of(context).textTheme.titleMedium),
            for (final task in _tasks)
              Card(
                child: ListTile(
                  title: Text('${task['prompt']}', maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                      '${task['task_id']} · ${(task['files'] as List?)?.length ?? 0} files · ${task['model'] ?? ''}'),
                  trailing: _stateChip('${task['state']}'),
                  onTap: () => _openTask(task),
                ),
              ),
          ],
        ),
      );
}

class _TaskDetail extends StatefulWidget {
  const _TaskDetail({required this.task, required this.base});
  final Map<String, dynamic> task;
  final Uri base;

  @override
  State<_TaskDetail> createState() => _TaskDetailState();
}

class _TaskDetailState extends State<_TaskDetail> {
  String _result = '';
  Uint8List? _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final id = widget.task['task_id'];
    try {
      final r = await makeApiCall(
          url: widget.base.resolve('/v1/local-tasks/$id/file?path=result.md').toString(),
          method: 'GET', headers: const {}, body: '', signOutOn401: false);
      if (r?.statusCode == 200 && mounted) setState(() => _result = utf8.decode(r!.bodyBytes));
    } catch (_) {}
    final png = (widget.task['files'] as List?)?.whereType<String>().firstWhere(
          (f) => f.endsWith('.png'),
          orElse: () => '',
        );
    if (png != null && png.isNotEmpty) {
      try {
        final r = await makeApiCall(
            url: widget.base.resolve('/v1/local-tasks/$id/file?path=$png').toString(),
            method: 'GET', headers: const {}, body: '', signOutOn401: false);
        if (r?.statusCode == 200 && mounted) setState(() => _image = r!.bodyBytes);
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (context, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.all(16),
          children: [
            Text('${widget.task['prompt']}', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text('${widget.task['task_id']} · ${widget.task['state']}',
                style: Theme.of(context).textTheme.bodySmall),
            const Divider(height: 24),
            if (_image != null) ...[Image.memory(_image!), const SizedBox(height: 12)],
            if (_result.isNotEmpty) SelectableText(_result),
            const Divider(height: 24),
            Text('Files', style: Theme.of(context).textTheme.titleSmall),
            for (final f in (widget.task['files'] as List?) ?? []) Text('$f', style: const TextStyle(fontSize: 12)),
          ],
        ),
      );
}

class _Location {
  const _Location(this.source, this.root, this.path, {this.size = 0});
  final FileSource source;
  final FileRoot root;
  final String path;
  final int size;
}

Future<List<FileSource>> _fileSources(RoomProvider room) async {
  final sources = <FileSource>[PhoneFileSource()];
  if (room.isConfigured && !room.usingRelay) {
    sources.add(LanFileSource(id: 'room1', name: 'Room1', base: room.baseUrl, token: room.token));
  }
  final response = await makeApiCall(
    url: Uri.parse(Env.apiBaseUrl ?? '').resolve('/v2/files/endpoints').toString(),
    headers: const {},
    method: 'GET',
    body: '',
    signOutOn401: false,
  );
  if (response?.statusCode == 200) {
    final root = jsonDecode(response!.body) as Map;
    for (final entry in (root['endpoints'] as List? ?? []).whereType<Map>()) {
      sources.add(LanFileSource(
        id: '${entry['name']}',
        name: '${entry['label'] ?? entry['name']}',
        base: '${entry['url']}',
        token: '${entry['token'] ?? ''}',
        apiPrefix: '',
      ));
    }
  }
  return sources;
}

class _SourcePicker extends StatefulWidget {
  const _SourcePicker({required this.sources});
  final List<FileSource> sources;

  @override
  State<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends State<_SourcePicker> {
  FileSource? _source;
  FileRoot? _root;
  String _path = '';
  Future<List<FileRoot>>? _roots;
  Future<List<FileEntry>>? _entries;

  void _open(FileRoot root, String path) => setState(() {
        _root = root;
        _path = path;
        _entries = _source!.list(root.id, path);
      });

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Choose input file'),
        content: SizedBox(
          width: 400,
          height: 330,
          child: _source == null
              ? ListView(children: [
                  for (final source in widget.sources)
                    ListTile(
                        title: Text(source.name),
                        onTap: () => setState(() {
                              _source = source;
                              _roots = source.roots();
                            })),
                ])
              : _root == null
                  ? FutureBuilder<List<FileRoot>>(
                      future: _roots,
                      builder: (context, snapshot) => _pickerList(
                          snapshot,
                          (root) => ListTile(
                                enabled: root.mounted,
                                title: Text(root.name),
                                onTap: root.mounted ? () => _open(root, '') : null,
                              )),
                    )
                  : FutureBuilder<List<FileEntry>>(
                      future: _entries,
                      builder: (context, snapshot) => _pickerList(snapshot, (entry) {
                        final path = p.posix.join(_path, entry.name);
                        return ListTile(
                          leading: Icon(entry.dir ? Icons.folder_outlined : Icons.description_outlined),
                          title: Text(entry.name),
                          onTap: entry.dir
                              ? () => _open(_root!, path)
                              : () => Navigator.pop(context, _Location(_source!, _root!, path, size: entry.size)),
                        );
                      }),
                    ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          if (_source != null)
            TextButton(
                onPressed: () => setState(() {
                      if (_root == null) {
                        _source = null;
                      } else if (_path.isEmpty) {
                        _root = null;
                      } else {
                        final parent = p.posix.dirname(_path);
                        _open(_root!, parent == '.' ? '' : parent);
                      }
                    }),
                child: const Text('Up')),
        ],
      );
}

Widget _pickerList<T>(AsyncSnapshot<List<T>> snapshot, Widget Function(T) row) {
  if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
  if (snapshot.hasError) return Text('${snapshot.error}');
  if (snapshot.data?.isNotEmpty != true) return const Center(child: Text('Empty folder'));
  return ListView(children: snapshot.data!.map(row).toList());
}
