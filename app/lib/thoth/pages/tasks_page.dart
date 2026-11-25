/// Tasks — drive-backed project workspaces on Room1.
///
/// Each task maps to a folder under the node's tasks root (inputs/, outputs/,
/// chat.jsonl). The console sends shell-like turns to codex (or the local LLM
/// fallback) which runs them inside the task folder — build, run, add files.
library;

import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/thoth/pages/fs_browser.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

class TasksPage extends StatefulWidget {
  const TasksPage({super.key});

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  List<dynamic> _tasks = const [];
  String _root = '';
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    final room = context.read<RoomProvider>();
    if (!room.isConfigured) {
      setState(() => _loading = false);
      return;
    }
    try {
      final info = await room.client.tasksInfo();
      if (mounted) {
        setState(() {
          _tasks = (info['tasks'] as List?) ?? const [];
          _root = '${info['root'] ?? ''}';
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _setRoot() async {
    final room = context.read<RoomProvider>();
    // Browse the node's filesystem (incl. mounted Drive) — or type a path.
    final ctl = TextEditingController(text: _root);
    String? picked;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Task folder location'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Tasks live under this folder on Room1 — codex runs inside '
              'each task folder. Point it at a mounted drive or the Google '
              'Drive mount to keep projects on synced storage.',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
          const SizedBox(height: 12),
          TextField(controller: ctl, decoration: const InputDecoration(labelText: 'absolute path')),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.folder_open, size: 18),
              label: const Text('Browse room storage…'),
              onPressed: () async {
                picked = await FsBrowserDialog.show(ctx, room.client,
                    startPath: ctl.text.trim().isEmpty ? null : ctl.text.trim());
                if (picked != null) ctl.text = picked!;
              },
            ),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Set')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final out = await room.client.setTasksRoot(ctl.text.trim());
      if (mounted) {
        setState(() => _root = '${out['root'] ?? _root}');
      }
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _create() async {
    final titleCtl = TextEditingController();
    final goalCtl = TextEditingController();
    String route = 'auto';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('New task'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: titleCtl, decoration: const InputDecoration(labelText: 'title')),
            TextField(
                controller: goalCtl,
                decoration: const InputDecoration(labelText: 'goal / brief'),
                maxLines: 3),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'auto', label: Text('auto')),
                ButtonSegment(value: 'codex', label: Text('codex')),
                ButtonSegment(value: 'local', label: Text('local')),
              ],
              selected: {route},
              onSelectionChanged: (s) => setDlg(() => route = s.first),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
          ],
        ),
      ),
    );
    if (ok != true || titleCtl.text.trim().isEmpty || !mounted) return;
    try {
      final task = await context
          .read<RoomProvider>()
          .client
          .createTask(titleCtl.text.trim(), goalCtl.text.trim(), route: route);
      await _refresh();
      final id = '${task['id'] ?? ''}';
      if (id.isNotEmpty && mounted && context.mounted) {
        routeToPage(context, TaskDetailPage(taskId: id));
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    return Scaffold(
      appBar: AppBar(title: const Text('Tasks'), actions: [
        IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh),
      ]),
      floatingActionButton:
          room.isConfigured ? FloatingActionButton(onPressed: _create, child: const Icon(Icons.add)) : null,
      body: !room.isConfigured
          ? const Center(child: Text('Set up Room1 first'))
          : _loading
              ? const Center(child: CircularProgressIndicator())
              : Column(children: [
                  if (_root.isNotEmpty)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.folder_open, size: 20),
                      title: Text(_root, style: OmiType.caption, overflow: TextOverflow.ellipsis),
                      subtitle: Text('task folder on Room1',
                          style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
                      trailing: TextButton(onPressed: _setRoot, child: const Text('Change')),
                      onTap: _setRoot,
                    ),
                  Expanded(
                    child: _tasks.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(OmiSpacing.lg),
                              child: Text(
                                'No tasks yet. A task is a folder on Room1 — codex '
                                'builds and runs projects in it, with files you add '
                                'from here or it fetches itself.',
                                textAlign: TextAlign.center,
                                style: OmiType.body.copyWith(color: OmiColors.textSecondary),
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _refresh,
                            child: ListView.builder(
                              padding: const EdgeInsets.all(OmiSpacing.md),
                              itemCount: _tasks.length,
                              itemBuilder: (ctx, i) {
                                final t = _tasks[i] is Map
                                    ? Map<String, dynamic>.from(_tasks[i])
                                    : <String, dynamic>{};
                                return Card(
                                  child: ListTile(
                                    leading: Icon(_statusIcon('${t['status']}')),
                                    title: Text('${t['title'] ?? t['id'] ?? 'task'}'),
                                    subtitle: Text('${t['status'] ?? ''}  ·  ${t['route'] ?? 'auto'}',
                                        style: OmiType.caption),
                                    trailing: const Icon(Icons.chevron_right),
                                    onTap: () =>
                                        routeToPage(context, TaskDetailPage(taskId: '${t['id']}')),
                                  ),
                                );
                              },
                            ),
                          ),
                  ),
                ]),
      bottomSheet: _error == null
          ? null
          : Padding(
              padding: const EdgeInsets.all(8),
              child: Text(_error!, style: OmiType.caption.copyWith(color: OmiColors.danger)),
            ),
    );
  }

  IconData _statusIcon(String status) => switch (status) {
        'running' => Icons.play_circle,
        'done' => Icons.check_circle,
        'failed' => Icons.error,
        'cancelled' => Icons.cancel,
        _ => Icons.folder_outlined,
      };
}

class TaskDetailPage extends StatefulWidget {
  const TaskDetailPage({super.key, required this.taskId});

  final String taskId;

  @override
  State<TaskDetailPage> createState() => _TaskDetailPageState();
}

class _TaskDetailPageState extends State<TaskDetailPage> {
  Map<String, dynamic> _task = const {};
  List<dynamic> _chat = const [];
  List<dynamic> _files = const [];
  final _chatCtl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : const {};

  Future<void> _refresh() async {
    final client = context.read<RoomProvider>().client;
    try {
      final results = await Future.wait([
        client.getTask(widget.taskId),
        client.taskChatLog(widget.taskId),
        client.taskFiles(widget.taskId),
      ]);
      if (mounted) {
        setState(() {
          _task = _map(results[0]);
          _chat = results[1] as List<dynamic>;
          _files = results[2] as List<dynamic>;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _send() async {
    final text = _chatCtl.text.trim();
    if (text.isEmpty) return;
    _chatCtl.clear();
    setState(() {
      _chat = [..._chat, {'role': 'user', 'text': text}];
      _busy = true;
    });
    try {
      final out = await context.read<RoomProvider>().client.taskChat(widget.taskId, text);
      final reply = out['reply'] ?? out['error'] ?? '(no reply)';
      if (mounted) {
        setState(() => _chat = [
              ..._chat,
              {'role': 'agent', 'text': '$reply'},
            ]);
      }
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _chat = [..._chat, {'role': 'agent', 'text': 'error: $e'}]);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _upload() async {
    final res = await FilePicker.platform.pickFiles(withData: true);
    final f = res?.files.firstOrNull;
    if (f == null || f.bytes == null || !mounted) return;
    try {
      await context.read<RoomProvider>().client.taskUploadInput(widget.taskId, f.name, f.bytes!);
      if (!mounted) return;
      setState(() => _error = null);
      await _refresh();
    } catch (e) {
      setState(() => _error = 'Upload failed: $e');
    }
  }

  Future<void> _runTask() async {
    setState(() => _busy = true);
    try {
      await context.read<RoomProvider>().client.runTask(widget.taskId);
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = '${_task['status'] ?? ''}';
    return Scaffold(
      appBar: AppBar(
        title: Text('${_task['title'] ?? widget.taskId}'),
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh)],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(OmiSpacing.md, OmiSpacing.sm, OmiSpacing.md, 0),
          child: Row(children: [
            Expanded(
              child: Text('${_task['goal'] ?? ''}',
                  style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 8),
            Chip(label: Text(status.isEmpty ? 'draft' : status), visualDensity: VisualDensity.compact),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'run task',
              icon: const Icon(Icons.play_arrow),
              onPressed: _busy ? null : _runTask,
            ),
          ]),
        ),
        const Divider(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(OmiSpacing.md),
            children: [
              for (final m in _chat)
                if (m is Map) _chatBubble('${m['role'] ?? '?'}', '${m['text'] ?? m['reply'] ?? ''}'),
              if (_chat.isEmpty)
                Text('Ask codex to build something — e.g. "write a script that '
                    'summarises inputs/report.csv into outputs/summary.md".',
                    style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
            ],
          ),
        ),
        if (_files.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.md),
              children: [
                for (final f in _files)
                  if (f is Map)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ActionChip(
                        avatar: const Icon(Icons.insert_drive_file, size: 14),
                        label: Text('${f['name'] ?? f['path']}', style: OmiType.caption),
                        onPressed: () => _showFile('${f['path'] ?? f['name']}'),
                      ),
                    ),
              ],
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.md),
            child: Text(_error!, style: OmiType.caption.copyWith(color: OmiColors.danger)),
          ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(OmiSpacing.sm),
            child: Row(children: [
              IconButton(icon: const Icon(Icons.attach_file), onPressed: _upload),
              Expanded(
                child: TextField(
                  controller: _chatCtl,
                  decoration: const InputDecoration(hintText: 'codex / shell…', isDense: true),
                  onSubmitted: (_) => _send(),
                ),
              ),
              IconButton(icon: const Icon(Icons.send), onPressed: _busy ? null : _send),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _chatBubble(String role, String text) {
    final user = role == 'user';
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        constraints: const BoxConstraints(maxWidth: 520),
        decoration: BoxDecoration(
          color: user ? OmiColors.accent.withValues(alpha: 0.2) : OmiColors.surface2,
          borderRadius: OmiRadius.mdAll,
        ),
        child: SelectableText(text, style: OmiType.footnote),
      ),
    );
  }

  Future<void> _showFile(String path) async {
    try {
      final out = await context.read<RoomProvider>().client.taskFile(widget.taskId, path);
      final data = out['data_b64'];
      final content = data is String ? utf8.decode(base64Decode(data), allowMalformed: true) : '$out';
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(path, style: OmiType.footnote),
          content: SingleChildScrollView(child: SelectableText(content, style: OmiType.caption)),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        ),
      );
    } catch (e) {
      setState(() => _error = '$e');
    }
  }
}
