/// Integrations card on the Room1 device page — Google Drive link,
/// mount state, and pointing the task workspace into the mounted drive.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'package:omi/thoth/pages/drive_connect_page.dart';
import 'package:omi/thoth/pages/fs_browser.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';

class IntegrationsCard extends StatefulWidget {
  const IntegrationsCard({super.key});

  @override
  State<IntegrationsCard> createState() => _IntegrationsCardState();
}

class _IntegrationsCardState extends State<IntegrationsCard> {
  Map<String, dynamic>? _drive;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    try {
      final d = await context.read<RoomProvider>().client.driveStatus();
      if (mounted) setState(() => _drive = d);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _connect() async {
    // In-app consent — whichever Google account the user signs in here
    // is the Drive that mounts. 'manual' → the paste-token fallback.
    final result = await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => const DriveConnectPage()));
    if (result == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final room = context.read<RoomProvider>();
      final out = result == DriveConnectPage.manualResult
          ? await _pasteToken(room)
          : await room.client.driveAuthorizeCode(result);
      if (out?['ok'] != true) {
        setState(() => _error = '${out?['error'] ?? 'link failed'}');
      }
      await _refresh();
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<Map<String, dynamic>?> _pasteToken(room) async {
    final tokenCtl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Paste rclone token'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
              'On any computer with a browser, run:\n\n'
              '  rclone authorize "drive"\n\n'
              'It opens Google sign-in, then prints a token blob like '
              '{"access_token":...}. Paste the whole thing below.',
            ),
            const SizedBox(height: OmiSpacing.md),
            TextField(
              controller: tokenCtl,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'rclone token (JSON)',
                hintText: '{"access_token":"...","refresh_token":"..."}',
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Link + mount')),
        ],
      ),
    );
    if (ok != true || tokenCtl.text.trim().isEmpty) return null;
    return room.client.driveAuthorize(tokenCtl.text.trim());
  }

  Future<void> _setTasksRootToDrive() async {
    final room = context.read<RoomProvider>();
    final mount = '${_drive?['mount'] ?? ''}';
    if (mount.isEmpty) return;
    final path = await FsBrowserDialog.show(context, room.client, startPath: mount);
    if (path == null || !mounted) return;
    try {
      await room.client.setTasksRoot(path);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Task workspace → $path')));
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _drive;
    final installed = d?['installed'] == true;
    final configured = d?['configured'] == true;
    final mounted_ = d?['mounted'] == true;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Integrations', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.sm),
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.cloud, color: mounted_ ? OmiColors.success : OmiColors.textSecondary),
            title: const Text('Google Drive'),
            subtitle: Text(
              d == null
                  ? 'checking…'
                  : !installed
                      ? 'rclone not installed on room1 — ${d['install_hint']}'
                      : mounted_
                          ? 'mounted at ${d['mount']}'
                          : configured
                              ? 'linked — not mounted'
                              : 'not linked',
              style: OmiType.caption,
            ),
            trailing: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : !installed
                    ? IconButton(
                        icon: const Icon(Icons.copy, size: 18),
                        tooltip: 'Copy install command',
                        onPressed: () => Clipboard.setData(
                            ClipboardData(text: '${d?['install_hint'] ?? ''}')),
                      )
                    : configured
                        ? TextButton(
                            onPressed: () async {
                              await context.read<RoomProvider>().client.driveMount();
                              await _refresh();
                            },
                            child: const Text('Mount'),
                          )
                        : TextButton(onPressed: _connect, child: const Text('Connect')),
          ),
          if (mounted_) ...[
            const Divider(height: OmiSpacing.md),
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.task_alt, size: 18),
              title: const Text('Task workspace on Drive'),
              subtitle: Text(
                d?['tasks_root_on_drive'] == true
                    ? 'tasks already live inside the Drive mount'
                    : 'point the codex task root at the Drive mount',
                style: OmiType.caption,
              ),
              trailing: d?['tasks_root_on_drive'] == true
                  ? Icon(Icons.check, color: OmiColors.success, size: 18)
                  : TextButton(onPressed: _setTasksRootToDrive, child: const Text('Set')),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: OmiSpacing.sm),
            Text(_error!, style: OmiType.caption.copyWith(color: OmiColors.danger)),
          ],
        ]),
      ),
    );
  }
}
