/// Room tab — Room1 node status, live presence/zone/activity predictions,
/// two-models-per-task switching, tasks, and the calibration entry point.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/thoth/pages/calibration_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';

class RoomPage extends StatefulWidget {
  const RoomPage({super.key});

  @override
  State<RoomPage> createState() => _RoomPageState();
}

class _RoomPageState extends State<RoomPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<RoomProvider>().startPolling();
    });
  }

  @override
  void deactivate() {
    context.read<RoomProvider>().stopPolling();
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    if (!room.isConfigured) return const _RoomSetup();
    return RefreshIndicator(
      onRefresh: room.refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(OmiSpacing.md),
        children: [
          _StatusCard(room: room),
          const SizedBox(height: OmiSpacing.md),
          _AiCard(room: room),
          const SizedBox(height: OmiSpacing.md),
          _ModelsCard(room: room),
          const SizedBox(height: OmiSpacing.md),
          _CalibrationCard(room: room),
          const SizedBox(height: OmiSpacing.md),
          _TasksCard(room: room),
        ],
      ),
    );
  }
}

// --- setup ---------------------------------------------------------------

class _RoomSetup extends StatefulWidget {
  const _RoomSetup();

  @override
  State<_RoomSetup> createState() => _RoomSetupState();
}

class _RoomSetupState extends State<_RoomSetup> {
  final _host = TextEditingController(text: 'thoth-chen.local');
  final _port = TextEditingController(text: '5000');
  final _token = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  String? _error;
  bool _busy = false;

  Future<void> _run(Future<void> Function() fn) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await fn();
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = context.read<RoomProvider>();
    return ListView(
      padding: const EdgeInsets.all(OmiSpacing.lg),
      children: [
        Text('Connect to Room1', style: OmiType.title1),
        const SizedBox(height: OmiSpacing.sm),
        const Text(
          'Room1 runs sensing, STT/TTS/LLM and tasks on your local network. '
          'Enter its address, then sign in with your Thothcraft account or paste the node token.',
        ),
        const SizedBox(height: OmiSpacing.lg),
        TextField(
          controller: _host,
          decoration: const InputDecoration(labelText: 'Room1 address', hintText: 'hostname or IP'),
        ),
        const SizedBox(height: OmiSpacing.sm),
        TextField(
          controller: _port,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Port'),
        ),
        const SizedBox(height: OmiSpacing.md),
        FilledButton(
          onPressed: _busy ? null : () => _run(() => room.configure(_host.text, int.tryParse(_port.text) ?? 5000)),
          child: const Text('Connect'),
        ),
        const Divider(height: OmiSpacing.xl),
        TextField(
          controller: _user,
          decoration: const InputDecoration(labelText: 'Account email'),
        ),
        const SizedBox(height: OmiSpacing.sm),
        TextField(
          controller: _pass,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Account password'),
        ),
        const SizedBox(height: OmiSpacing.md),
        OutlinedButton(
          onPressed: _busy ? null : () => _run(() => room.login(_user.text, _pass.text)),
          child: const Text('Sign in (gets node token)'),
        ),
        const SizedBox(height: OmiSpacing.md),
        TextField(
          controller: _token,
          obscureText: true,
          decoration: const InputDecoration(labelText: '…or paste node token directly'),
        ),
        const SizedBox(height: OmiSpacing.sm),
        TextButton(
          onPressed: _busy ? null : () => _run(() => room.setToken(_token.text)),
          child: const Text('Use token'),
        ),
        if (_error != null) ...[
          const SizedBox(height: OmiSpacing.md),
          Text(_error!, style: TextStyle(color: OmiColors.danger)),
        ],
      ],
    );
  }
}

// --- cards -----------------------------------------------------------------

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.room});
  final RoomProvider room;

  @override
  Widget build(BuildContext context) {
    final latest = room.taskModels['latest'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.circle, size: 10, color: room.connected ? OmiColors.success : OmiColors.danger),
            const SizedBox(width: OmiSpacing.xs),
            Text(room.baseUrl, style: OmiType.title3),
            const Spacer(),
            if (room.lastError != null)
              Flexible(child: Text(room.lastError!, style: OmiType.caption.copyWith(color: OmiColors.danger))),
          ]),
          const SizedBox(height: OmiSpacing.sm),
          if (latest is Map)
            for (final task in ['presence', 'zone', 'activity']) _LiveRow(task: task, latest: latest[task]),
        ]),
      ),
    );
  }
}

class _LiveRow extends StatelessWidget {
  const _LiveRow({required this.task, required this.latest});
  final String task;
  final dynamic latest;

  @override
  Widget build(BuildContext context) {
    String value = '—';
    String model = '';
    if (latest is Map) {
      value = '${latest['label'] ?? '—'}'
          '${latest['confidence'] != null ? '  ${(100 * (latest['confidence'] as num)).toStringAsFixed(0)}%' : ''}';
      model = '${latest['model'] ?? ''}';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        SizedBox(width: 88, child: Text(task, style: OmiType.caption)),
        Expanded(child: Text(value, style: OmiType.body)),
        Text(model, style: OmiType.caption),
      ]),
    );
  }
}

class _AiCard extends StatelessWidget {
  const _AiCard({required this.room});
  final RoomProvider room;

  @override
  Widget build(BuildContext context) {
    final ai = room.aiStatus;
    if (ai.isEmpty) return const SizedBox.shrink();
    Widget row(String name) {
      final svc = ai[name];
      if (svc is! Map) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          SizedBox(width: 88, child: Text(name, style: OmiType.caption)),
          Expanded(child: Text('${svc['status'] ?? '—'}', style: OmiType.body)),
          Text('${svc['model'] ?? svc['binary'] ?? ''}', style: OmiType.caption),
        ]),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('On-device AI', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.sm),
          row('stt'),
          row('tts'),
          row('llm'),
        ]),
      ),
    );
  }
}

class _ModelsCard extends StatelessWidget {
  const _ModelsCard({required this.room});
  final RoomProvider room;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Task models', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.sm),
          for (final task in ['presence', 'zone', 'activity'])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                SizedBox(width: 88, child: Text(task, style: OmiType.caption)),
                Expanded(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: room.activeModelFor(task),
                    items: [
                      for (final m in room.modelsFor(task)) DropdownMenuItem(value: m, child: Text(m)),
                    ],
                    onChanged: (v) => v == null ? null : room.setModel(task, v),
                  ),
                ),
              ]),
            ),
        ]),
      ),
    );
  }
}

class _CalibrationCard extends StatelessWidget {
  const _CalibrationCard({required this.room});
  final RoomProvider room;

  @override
  Widget build(BuildContext context) {
    final cal = room.calibrationStatus;
    final calInfo = cal['calibration'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Calibration', style: OmiType.title3)),
            TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CalibrationPage())),
              child: const Text('Start wizard'),
            ),
          ]),
          if (cal['active'] == true)
            Text('Session in progress (${cal['kind']}) — open the wizard', style: OmiType.caption),
          if (calInfo is Map) ...[
            const SizedBox(height: OmiSpacing.xs),
            Text(
              'Room calibrated: ${calInfo['room_calibrated_at'] != null ? 'yes' : 'no'}'
              '${calInfo['r_th_m'] != null ? '  ·  near/far ${calInfo['r_th_m']} m' : ''}',
              style: OmiType.caption,
            ),
          ],
        ]),
      ),
    );
  }
}

class _TasksCard extends StatelessWidget {
  const _TasksCard({required this.room});
  final RoomProvider room;

  Future<void> _createTask(BuildContext context) async {
    final title = TextEditingController();
    final goal = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New task'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: title, decoration: const InputDecoration(labelText: 'Title')),
          TextField(controller: goal, maxLines: 3, decoration: const InputDecoration(labelText: 'Goal')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
        ],
      ),
    );
    if (ok == true && title.text.isNotEmpty && goal.text.isNotEmpty) {
      await room.createTask(title.text, goal.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Tasks', style: OmiType.title3)),
            IconButton(onPressed: () => _createTask(context), icon: const Icon(Icons.add)),
          ]),
          if (room.tasks.isEmpty) Text('No tasks yet', style: OmiType.caption),
          for (final t in room.tasks)
            if (t is Map)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('${t['title'] ?? t['id']}'),
                subtitle: Text('${t['status'] ?? ''} — ${t['route'] ?? ''}', style: OmiType.caption),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (t['status'] != 'running')
                    IconButton(icon: const Icon(Icons.play_arrow), onPressed: () => room.runTask('${t['id']}')),
                  if (t['status'] == 'running')
                    IconButton(icon: const Icon(Icons.stop), onPressed: () => room.cancelTask('${t['id']}')),
                ]),
              ),
        ]),
      ),
    );
  }
}
