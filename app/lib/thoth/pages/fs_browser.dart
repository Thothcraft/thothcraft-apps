/// Scoped filesystem browser over the node's ``/api/v1/fs`` — used to
/// pick a tasks root (e.g. inside the Google Drive mount) or inspect the
/// room node's storage.
library;

import 'package:flutter/material.dart';

import 'package:omi/thoth/room_client.dart';
import 'package:omi/ui/ui.dart';

/// Pops with the chosen absolute path (String) or null.
class FsBrowserDialog extends StatefulWidget {
  const FsBrowserDialog({super.key, required this.client, this.startPath});

  final RoomClient client;
  final String? startPath;

  static Future<String?> show(BuildContext context, RoomClient client, {String? startPath}) {
    return showDialog<String>(
      context: context,
      builder: (_) => FsBrowserDialog(client: client, startPath: startPath),
    );
  }

  @override
  State<FsBrowserDialog> createState() => _FsBrowserDialogState();
}

class _FsBrowserDialogState extends State<FsBrowserDialog> {
  String _path = '';
  String? _parent;
  List<dynamic> _entries = const [];
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load(widget.startPath ?? '~');
  }

  Future<void> _load(String path) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final out = await widget.client.fsList(path);
      if (out['ok'] == true) {
        setState(() {
          _path = '${out['path']}';
          _parent = out['parent'] as String?;
          _entries = (out['entries'] as List?) ?? const [];
        });
      } else {
        setState(() => _error = '${out['error'] ?? 'cannot list'}');
      }
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dirs = _entries.where((e) => e is Map && e['dir'] == true).toList();
    return AlertDialog(
      title: const Text('Browse room storage'),
      content: SizedBox(
        width: 420,
        height: 380,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            IconButton(
              icon: const Icon(Icons.arrow_upward, size: 18),
              onPressed: _parent != null && _parent != _path ? () => _load(_parent!) : null,
            ),
            Expanded(child: Text(_path, style: OmiType.caption, overflow: TextOverflow.ellipsis)),
            if (_loading)
              const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          ]),
          const Divider(height: 1),
          Expanded(
            child: dirs.isEmpty && !_loading
                ? Center(child: Text(_error ?? 'No folders here', style: OmiType.caption))
                : ListView(children: [
                    for (final e in dirs)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.folder, size: 18),
                        title: Text('${e['name']}'),
                        onTap: () => _load('$_path/${e['name']}'),
                      ),
                  ]),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _path.isEmpty ? null : () => Navigator.pop(context, _path),
          child: const Text('Use this folder'),
        ),
      ],
    );
  }
}
