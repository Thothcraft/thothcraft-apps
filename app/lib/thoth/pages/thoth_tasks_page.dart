/// Tasks tab for the Thoth profile — the approval-gated task-graph queue.
///
/// Same surface as the macOS Tasks pane: one card per task with status,
/// step progress and the live step's ask. `pending_approval` cards offer
/// Approve & run / Modify; `waiting` cards answer the agent's question or
/// approve/reject an approval gate; running tasks can pause/stop, failed
/// ones retry. Controls POST /v1/thoth/tasks/{id}/control.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:omi/thoth/thoth_gateway.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/widgets/home_bottom_bar.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/ui/omi_tokens.dart' show OmiHaptics;

class ThothTasksPage extends StatefulWidget {
  const ThothTasksPage({super.key, this.loadTasks});

  /// Injectable for tests; defaults to the gateway list call.
  final Future<Map<String, dynamic>> Function()? loadTasks;

  @override
  State<ThothTasksPage> createState() => _ThothTasksPageState();
}

class _ThothTasksPageState extends State<ThothTasksPage> {
  List<Map<String, dynamic>> _tasks = const [];
  bool _loading = true;
  bool _offline = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _poll = Timer.periodic(const Duration(seconds: 6), (_) => unawaited(_refresh(quiet: true)));
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh({bool quiet = false}) async {
    try {
      final res = await (widget.loadTasks ?? () => ThothGateway.call('tasks'))();
      if (!mounted) return;
      setState(() {
        _tasks = ((res['tasks'] as List?) ?? const [])
            .whereType<Map>()
            .map((t) => Map<String, dynamic>.from(t))
            .toList();
        _offline = false;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() {
        _offline = true;
        _loading = false;
      });
    }
  }

  Future<void> _control(String taskId, String action,
      {String text = '', String? step, bool? approve}) async {
    OmiHaptics.selection();
    try {
      await ThothGateway.call('tasks/$taskId/control', body: {
        'action': action,
        if (text.isNotEmpty) 'text': text,
        if (step != null) 'step': step,
        if (approve != null) 'approve': approve,
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
    unawaited(_refresh(quiet: true));
  }

  Future<void> _modifyDialog(Map<String, dynamic> task) async {
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.l10n.modify),
        content: TextField(
          key: const Key('thoth_task_modify_field'),
          controller: ctl,
          autofocus: true,
          maxLines: 3,
          decoration: InputDecoration(hintText: context.l10n.taskParamsHint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(context.l10n.cancel)),
          TextButton(
            key: const Key('thoth_task_modify_submit'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(context.l10n.send),
          ),
        ],
      ),
    );
    if (ok == true && ctl.text.trim().isNotEmpty) {
      await _control('${task['id']}', 'modify', text: ctl.text.trim());
    }
  }

  Future<void> _answerDialog(Map<String, dynamic> task, Map<String, dynamic> step) async {
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${step['ask'] ?? context.l10n.answer}'),
        content: TextField(
          key: const Key('thoth_task_answer_field'),
          controller: ctl,
          autofocus: true,
          maxLines: 3,
          decoration: InputDecoration(hintText: context.l10n.answerHint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(context.l10n.cancel)),
          TextButton(
            key: const Key('thoth_task_answer_submit'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(context.l10n.send),
          ),
        ],
      ),
    );
    if (ok == true && ctl.text.trim().isNotEmpty) {
      await _control('${task['id']}', 'answer', text: ctl.text.trim(), step: '${step['id']}');
    }
  }

  String _statusLabel(BuildContext context, String status) {
    final l10n = context.l10n;
    switch (status) {
      case 'pending_approval':
        return l10n.taskNeedsApproval;
      case 'queued':
        return l10n.taskQueued;
      case 'running':
        return l10n.taskRunning;
      case 'waiting':
        return l10n.taskWaitingInput;
      case 'paused':
        return l10n.paused;
      case 'failed':
        return l10n.taskFailed;
      case 'done':
        return l10n.done;
      case 'cancelled':
        return l10n.cancelled;
      default:
        return status;
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'done':
        return OmiColors.success;
      case 'failed':
      case 'cancelled':
        return OmiColors.danger;
      case 'pending_approval':
      case 'waiting':
        return OmiColors.warning;
      default:
        return OmiColors.textSecondary;
    }
  }

  Widget _taskCard(Map<String, dynamic> task) {
    final l10n = context.l10n;
    final status = '${task['status'] ?? ''}';
    final steps = (task['steps'] as List?) ?? const [];
    final progress = task['progress'] as Map?;
    final live = steps.whereType<Map>().firstWhere(
        (s) => s['status'] == 'running' || s['status'] == 'waiting',
        orElse: () => const {});
    final ask = '${live['ask'] ?? ''}';
    final error = '${task['error'] ?? ''}';
    final waitingKind = '${live['kind'] ?? ''}';
    return Card(
      margin: const EdgeInsets.only(bottom: OmiSpacing.sm),
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(
                child: Text('${task['title'] ?? task['id'] ?? ''}',
                    style: OmiType.subhead.copyWith(fontWeight: FontWeight.w600)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: _statusColor(status).withValues(alpha: 0.15),
                  borderRadius: OmiRadius.pillAll,
                ),
                child: Text(_statusLabel(context, status),
                    style: OmiType.caption.copyWith(color: _statusColor(status))),
              ),
            ]),
            if (progress != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  l10n.taskStepsProgress('${progress['done'] ?? 0}', '${progress['total'] ?? 0}'),
                  style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
                ),
              ),
            if (ask.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(ask, style: OmiType.caption.copyWith(color: OmiColors.textPrimary)),
              ),
            if (error.isNotEmpty && status == 'failed')
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(error,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: OmiType.caption.copyWith(color: OmiColors.danger)),
              ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 4, children: [
              if (status == 'pending_approval') ...[
                OmiButton(
                  key: const Key('thoth_task_approve_run'),
                  size: OmiButtonSize.compact,
                  label: l10n.approveAndRun,
                  onPressed: () => _control('${task['id']}', 'launch'),
                ),
                OmiButton.tertiary(
                  key: const Key('thoth_task_modify'),
                  size: OmiButtonSize.compact,
                  label: l10n.modify,
                  onPressed: () => _modifyDialog(task),
                ),
              ],
              if (status == 'waiting' && waitingKind == 'agent')
                OmiButton(
                  key: const Key('thoth_task_answer'),
                  size: OmiButtonSize.compact,
                  label: l10n.answer,
                  onPressed: () => _answerDialog(task, Map<String, dynamic>.from(live)),
                ),
              if (status == 'waiting' && waitingKind == 'approve') ...[
                OmiButton(
                  key: const Key('thoth_task_gate_approve'),
                  size: OmiButtonSize.compact,
                  label: l10n.approve,
                  onPressed: () =>
                      _control('${task['id']}', 'approve', step: '${live['id']}', approve: true),
                ),
                OmiButton.destructive(
                  key: const Key('thoth_task_gate_reject'),
                  size: OmiButtonSize.compact,
                  label: l10n.reject,
                  onPressed: () =>
                      _control('${task['id']}', 'approve', step: '${live['id']}', approve: false),
                ),
              ],
              if (status == 'running')
                OmiButton.tertiary(
                  key: const Key('thoth_task_pause'),
                  size: OmiButtonSize.compact,
                  label: l10n.pause,
                  onPressed: () => _control('${task['id']}', 'pause'),
                ),
              if (status == 'paused')
                OmiButton(
                  key: const Key('thoth_task_resume'),
                  size: OmiButtonSize.compact,
                  label: l10n.resume,
                  onPressed: () => _control('${task['id']}', 'resume'),
                ),
              if (status == 'failed')
                OmiButton(
                  key: const Key('thoth_task_retry'),
                  size: OmiButtonSize.compact,
                  label: l10n.retry,
                  onPressed: () => _control('${task['id']}', 'retry'),
                ),
              if (status == 'running' || status == 'paused' || status == 'waiting')
                OmiButton.destructive(
                  key: const Key('thoth_task_stop'),
                  size: OmiButtonSize.compact,
                  label: l10n.stop,
                  onPressed: () => _control('${task['id']}', 'stop'),
                ),
            ]),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        key: const Key('thoth_tasks_page'),
        padding: EdgeInsets.fromLTRB(16, 4, 16, homeBottomClearance(context)),
        children: [
          Row(children: [
            Expanded(child: Text(l10n.tasks, style: Theme.of(context).textTheme.headlineSmall)),
            Text(_offline
                ? l10n.offline
                : _loading
                    ? l10n.loading
                    : l10n.connected),
            IconButton(
              key: const Key('thoth_tasks_refresh'),
              tooltip: l10n.refresh,
              onPressed: () => unawaited(_refresh()),
              icon: const Icon(Icons.refresh, size: 18),
            ),
          ]),
          if (!_loading && _tasks.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text(l10n.noTasksYet,
                    style: OmiType.subhead.copyWith(color: OmiColors.textSecondary)),
              ),
            ),
          for (final t in _tasks) _taskCard(t),
        ],
      ),
    );
  }
}
