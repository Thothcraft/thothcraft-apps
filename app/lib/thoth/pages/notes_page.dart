/// Obsidian-style notes — plain `.md` files under `Notes/` on the shared
/// file server (same store the desktop Notes panel edits), with
/// `[[wikilinks]]`, backlinks and debounced autosave.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/thoth/files_client.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

class _NoteRef {
  const _NoteRef(this.name, this.path);
  final String name;
  final String path;
}

class NotesPage extends StatefulWidget {
  const NotesPage({super.key});

  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  FileSource? _source;
  String _rootId = '';
  bool _loading = true;
  String? _error;
  List<_NoteRef> _notes = const [];
  final Map<String, String> _byName = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _discover());
  }

  Future<void> _discover() async {
    final sources = <FileSource>[];
    final room = context.read<RoomProvider>();
    if (room.isConfigured && room.connected) {
      sources
          .add(LanFileSource(id: 'room1', name: 'Room1', base: room.baseUrl, token: room.token, apiPrefix: '/api/v1'));
    }
    try {
      final resp = await makeApiCall(
          url: '${Env.apiBaseUrl}v2/files/endpoints', headers: const {}, method: 'GET', body: '', signOutOn401: false);
      if (resp != null && resp.statusCode == 200) {
        for (final e in (jsonDecode(resp.body)['endpoints'] as List? ?? const []).whereType<Map>()) {
          sources.add(LanFileSource(
              id: '${e['name']}',
              name: '${e['label'] ?? e['name']}',
              base: '${e['url']}',
              token: '${e['token'] ?? ''}',
              apiPrefix: ''));
        }
      }
    } catch (_) {}
    sources.add(PhoneFileSource());

    // First source that can hold a Notes/ directory wins.
    for (final src in sources) {
      try {
        final roots = await src.roots();
        final root = roots.where((r) => r.mounted && !r.readOnly).firstOrNull ?? roots.firstOrNull;
        if (root == null) continue;
        try {
          await src.list(root.id, 'Notes');
        } catch (_) {
          try {
            await src.mkdir(root.id, 'Notes');
          } catch (_) {
            continue;
          }
        }
        setState(() {
          _source = src;
          _rootId = root.id;
        });
        await _refresh();
        return;
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _loading = false;
        _error = 'No writable file source reachable.';
      });
    }
  }

  Future<void> _refresh() async {
    final src = _source;
    if (src == null) return;
    final found = <_NoteRef>[];
    final index = <String, String>{};
    Future<void> walk(String dir) async {
      for (final e in await src.list(_rootId, dir)) {
        final path = dir.isEmpty ? e.name : '$dir/${e.name}';
        if (e.dir) {
          await walk(path);
        } else if (e.name.toLowerCase().endsWith('.md')) {
          final name = e.name.replaceAll(RegExp(r'\.md$', caseSensitive: false), '');
          found.add(_NoteRef(name, path));
          index[name] = path;
        }
      }
    }

    try {
      await walk('Notes');
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _notes = found..sort((a, b) => a.name.compareTo(b.name));
      _byName
        ..clear()
        ..addAll(index);
      _loading = false;
      _error = null;
    });
  }

  Future<void> _openByName(String name) async {
    final path = _byName[name] ?? 'Notes/$name.md';
    await _open(path);
  }

  Future<void> _open(String path) async {
    final src = _source;
    if (src == null) return;
    String body = '';
    try {
      body = utf8.decode(await src.read(_rootId, path));
    } catch (_) {}
    if (!mounted) return;
    await routeToPage(
      context,
      _NoteEditor(
        source: src,
        rootId: _rootId,
        path: path,
        initialBody: body,
        byName: _byName,
        onChanged: () {},
      ),
    );
    await _refresh();
  }

  Future<void> _newNote() async {
    final name = 'Note ${DateTime.now().toIso8601String().substring(0, 16).replaceAll(':', '')}';
    await _openByName(name);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Notes')),
      floatingActionButton: FloatingActionButton(
        key: const Key('notes_new'),
        onPressed: _newNote,
        child: const Icon(Icons.add),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
              : _notes.isEmpty
                  ? const Center(child: Text('No notes yet — tap + to write one.'))
                  : RefreshIndicator(
                      onRefresh: _refresh,
                      child: ListView.builder(
                        itemCount: _notes.length,
                        itemBuilder: (context, i) {
                          final n = _notes[i];
                          return ListTile(
                            leading: const Icon(Icons.description_outlined),
                            title: Text(n.name),
                            subtitle: n.path.contains('/') ? Text(n.path, style: OmiType.footnote) : null,
                            onTap: () => _open(n.path),
                          );
                        },
                      ),
                    ),
    );
  }
}

class _NoteEditor extends StatefulWidget {
  const _NoteEditor({
    required this.source,
    required this.rootId,
    required this.path,
    required this.initialBody,
    required this.byName,
    required this.onChanged,
  });

  final FileSource source;
  final String rootId;
  final String path;
  final String initialBody;
  final Map<String, String> byName;
  final VoidCallback onChanged;

  @override
  State<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<_NoteEditor> {
  late final TextEditingController _ctrl;
  Timer? _saveTimer;
  bool _preview = false;
  bool _dirty = false;
  List<String> _backlinks = const [];

  static final _wikilink = RegExp(r'\[\[([^\]]+)\]\]');

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialBody);
    _ctrl.addListener(_onEdit);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scanBacklinks());
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _onEdit() {
    _dirty = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 900), _save);
  }

  Future<void> _save() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      await widget.source.write(widget.rootId, widget.path, utf8.encode(_ctrl.text));
      widget.onChanged();
    } catch (_) {
      _dirty = true;
    }
  }

  Future<void> _scanBacklinks() async {
    final self = widget.path.split('/').last.replaceAll(RegExp(r'\.md$', caseSensitive: false), '');
    final hits = <String>[];
    Future<void> walk(String dir) async {
      for (final e in await widget.source.list(widget.rootId, dir)) {
        final path = dir.isEmpty ? e.name : '$dir/${e.name}';
        if (e.dir) {
          await walk(path);
        } else if (path != widget.path && e.name.toLowerCase().endsWith('.md')) {
          try {
            final body = utf8.decode(await widget.source.read(widget.rootId, path));
            if (body.contains('[[$self]]')) hits.add(path);
          } catch (_) {}
        }
      }
    }

    try {
      await walk('Notes');
    } catch (_) {}
    if (mounted) setState(() => _backlinks = hits);
  }

  Future<void> _openLink(String name) async {
    final path = widget.byName[name] ?? 'Notes/$name.md';
    String body = '';
    try {
      body = utf8.decode(await widget.source.read(widget.rootId, path));
    } catch (_) {}
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => _NoteEditor(
        source: widget.source,
        rootId: widget.rootId,
        path: path,
        initialBody: body,
        byName: widget.byName,
        onChanged: widget.onChanged,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.path.split('/').last.replaceAll(RegExp(r'\.md$', caseSensitive: false), '');
    return PopScope(
      onPopInvokedWithResult: (_, __) => _save(),
      child: Scaffold(
        appBar: AppBar(
          title: Text(title),
          actions: [
            IconButton(
              key: const Key('note_preview_toggle'),
              tooltip: _preview ? 'Edit' : 'Preview',
              icon: Icon(_preview ? Icons.edit : Icons.visibility_outlined),
              onPressed: () => setState(() => _preview = !_preview),
            ),
          ],
        ),
        body: _preview
            ? Markdown(
                // [[wikilinks]] aren't markdown — rewrite them into links a
                // note: scheme so onTapLink can route them.
                data: _ctrl.text.replaceAllMapped(
                  _wikilink,
                  (m) => '[${m[1]}](note:${Uri.encodeComponent(m[1]!)})',
                ),
                padding: const EdgeInsets.all(16),
                onTapLink: (_, href, __) {
                  if (href != null && href.startsWith('note:')) {
                    _openLink(Uri.decodeComponent(href.substring(5)));
                  }
                },
                styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
                  a: const TextStyle(color: Colors.lightBlueAccent, decoration: TextDecoration.none),
                ),
              )
            : Column(children: [
                Expanded(
                  child: TextField(
                    key: const Key('note_editor'),
                    controller: _ctrl,
                    expands: true,
                    maxLines: null,
                    minLines: null,
                    textAlignVertical: TextAlignVertical.top,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
                    decoration: const InputDecoration(
                      contentPadding: EdgeInsets.all(16),
                      border: InputBorder.none,
                      hintText: 'Write markdown — [[link]] another note by name.',
                    ),
                  ),
                ),
                if (_backlinks.isNotEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: Color(0xFF3F3F46))),
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        const Text('Linked from:', style: TextStyle(color: Colors.grey)),
                        for (final path in _backlinks)
                          ActionChip(
                            label: Text(
                              path.split('/').last.replaceAll(RegExp(r'\.md$', caseSensitive: false), ''),
                            ),
                            onPressed: () => _openLink(
                              path.split('/').last.replaceAll(RegExp(r'\.md$', caseSensitive: false), ''),
                            ),
                          ),
                      ],
                    ),
                  ),
              ]),
      ),
    );
  }
}
