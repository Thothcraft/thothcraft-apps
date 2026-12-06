/// Runs file-assisted tasks on the local Brain and saves results to a chosen device folder.
import 'dart:convert';
import 'dart:io';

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

class _Location {
  const _Location(this.source, this.root, this.path, {this.size = 0});
  final FileSource source;
  final FileRoot root;
  final String path;
  final int size;
  String get display => '${source.name} / ${root.name}${path.isEmpty ? '' : ' / $path'}';
}

class _Input {
  const _Input(this.name, this.text, this.bytes);
  final String name;
  final String text;
  final List<int> bytes;
}

class _LocalFileTaskPageState extends State<LocalFileTaskPage> {
  final _prompt = TextEditingController();
  final _inputs = <_Input>[];
  late Future<List<FileSource>> _sources;
  _Location? _destination;
  bool _busy = false;
  String? _error;
  String? _result;
  String? _jobFolder;
  bool _saved = false;
  List<_Input> _completedInputs = const [];

  @override
  void initState() {
    super.initState();
    _sources = _fileSources(context.read<RoomProvider>());
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _pick({required bool folder}) async {
    try {
      final sources = await _sources;
      if (!mounted) return;
      final choice = await showDialog<_Location>(
        context: context,
        builder: (_) => _SourcePicker(sources: sources, folder: folder),
      );
      if (choice == null || !mounted) return;
      if (folder) {
        setState(() => _destination = choice);
      } else {
        if (choice.size > 50000) throw FileSourceException('Choose a text file up to 50 KB.');
        final bytes = await choice.source.read(choice.root.id, choice.path);
        _addInput(p.posix.basename(choice.path), bytes);
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _addInput(String name, List<int> bytes) {
    if (_inputs.length >= 16 ||
        bytes.length > 50000 ||
        _inputs.fold<int>(0, (n, i) => n + i.text.length) + bytes.length > 100000) {
      throw FileSourceException('Up to 16 text files, 50 KB per file and 100 KB total.');
    }
    final data = utf8.decode(bytes);
    if (data.contains('\u0000') || name != p.basename(name) || name.contains('\\') || name == '.' || name == '..') {
      throw FileSourceException('Choose readable UTF-8 text files.');
    }
    if (_inputs.any((input) => input.name == name)) {
      throw FileSourceException('An input named $name is already selected.');
    }
    if (mounted) setState(() => _inputs.add(_Input(name, data, bytes)));
  }

  Future<void> _pickPhoneFile() async {
    try {
      final result = await FilePicker.platform.pickFiles();
      final file = result?.files.single;
      if (file?.path == null) return;
      if (file!.size > 50000) throw FileSourceException('Choose a text file up to 50 KB.');
      _addInput(file.name, await File(file.path!).readAsBytes());
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _run() async {
    final prompt = _prompt.text.trim();
    if (prompt.isEmpty || _destination == null) {
      setState(() => _error = 'Enter a prompt and select a working folder.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      _saved = false;
    });
    try {
      final endpoint = Uri.parse(Env.apiBaseUrl ?? '');
      final address = InternetAddress.tryParse(endpoint.host);
      final octets = address?.rawAddress;
      final privateV4 = octets != null &&
          octets.length == 4 &&
          (octets[0] == 10 ||
              octets[0] == 127 ||
              (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) ||
              (octets[0] == 192 && octets[1] == 168));
      if (!['http', 'https'].contains(endpoint.scheme) ||
          !(privateV4 || address?.isLoopback == true || endpoint.host.endsWith('.local'))) {
        throw FileSourceException('Connect the app to the local Brain before sending files.');
      }
      final response = await makeApiCall(
        url: endpoint.resolve('/v1/local-tasks/run').toString(),
        method: 'POST',
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'prompt': prompt,
          'inputs': [
            for (final input in _inputs) {'name': input.name, 'text': input.text}
          ],
        }),
        timeout: const Duration(seconds: 120),
        retries: 0,
        retryServerErrors: false,
        signOutOn401: false,
      );
      if (response == null) throw FileSourceException('The local Brain did not respond.');
      final body = jsonDecode(response.body) as Map;
      if (response.statusCode != 200) throw FileSourceException('${body['detail'] ?? 'Local model unavailable'}');
      final result = body['content'];
      if (result is! String || result.isEmpty) throw FileSourceException('The local model returned no result.');
      _result = result;
      _completedInputs = List.of(_inputs);
      _jobFolder = 'task-${DateTime.now().microsecondsSinceEpoch}';
      await _save();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final destination = _destination!;
    final root = destination.root.id;
    final dir = p.posix.join(destination.path, _jobFolder!);
    final inputs = p.posix.join(dir, 'inputs');
    final outputs = p.posix.join(dir, 'outputs');
    final source = destination.source;
    await source.mkdir(root, dir);
    await source.mkdir(root, inputs);
    await source.mkdir(root, outputs);
    for (final input in _completedInputs) {
      await source.write(root, p.posix.join(inputs, input.name), input.bytes);
    }
    await source.write(root, p.posix.join(outputs, 'result.md'), utf8.encode(_result!));
    if (mounted) setState(() => _saved = true);
  }

  Future<void> _retrySave() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _save();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('New local task')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
                controller: _prompt,
                enabled: !_busy,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'Prompt')),
            const SizedBox(height: 16),
            Wrap(spacing: 8, children: [
              OutlinedButton(onPressed: _busy ? null : _pickPhoneFile, child: const Text('Add phone file')),
              OutlinedButton(
                  onPressed: _busy ? null : () => _pick(folder: false), child: const Text('Add device or Drive file')),
            ]),
            for (final input in _inputs)
              ListTile(
                title: Text(input.name),
                trailing: IconButton(
                  tooltip: 'Remove input',
                  onPressed: _busy ? null : () => setState(() => _inputs.remove(input)),
                  icon: const Icon(Icons.close),
                ),
              ),
            ListTile(
              leading: const Icon(Icons.folder_open),
              title: const Text('Working folder'),
              subtitle: Text(_destination?.display ?? 'Select an app, device, or mounted Drive folder'),
              onTap: _busy ? null : () => _pick(folder: true),
            ),
            FilledButton(onPressed: _busy ? null : _run, child: Text(_busy ? 'Working…' : 'Run on local Brain')),
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            if (_result != null) ...[
              if (_saved)
                Text('Saved in ${_destination!.display} / $_jobFolder')
              else
                OutlinedButton(onPressed: _busy ? null : _retrySave, child: const Text('Retry saving files')),
              const SizedBox(height: 12),
              SelectableText(_result!),
            ],
          ],
        ),
      );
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
  const _SourcePicker({required this.sources, required this.folder});
  final List<FileSource> sources;
  final bool folder;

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
        title: Text(widget.folder ? 'Choose working folder' : 'Choose input file'),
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
                                enabled: root.mounted && (!widget.folder || !root.readOnly),
                                title: Text(root.name),
                                onTap:
                                    root.mounted && (!widget.folder || !root.readOnly) ? () => _open(root, '') : null,
                              )),
                    )
                  : FutureBuilder<List<FileEntry>>(
                      future: _entries,
                      builder: (context, snapshot) => _pickerList(snapshot, (entry) {
                        final path = p.posix.join(_path, entry.name);
                        return ListTile(
                          leading: Icon(entry.dir ? Icons.folder_outlined : Icons.description_outlined),
                          title: Text(entry.name),
                          enabled: entry.dir || !widget.folder,
                          onTap: entry.dir
                              ? () => _open(_root!, path)
                              : widget.folder
                                  ? null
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
          if (widget.folder && _root != null)
            FilledButton(
              onPressed: () => Navigator.pop(context, _Location(_source!, _root!, _path)),
              child: const Text('Use folder'),
            ),
        ],
      );
}

Widget _pickerList<T>(AsyncSnapshot<List<T>> snapshot, Widget Function(T) row) {
  if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
  if (snapshot.hasError) return Text('${snapshot.error}');
  if (snapshot.data?.isNotEmpty != true) return const Center(child: Text('Empty folder'));
  return ListView(children: snapshot.data!.map(row).toList());
}
