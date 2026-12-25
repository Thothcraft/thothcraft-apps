/// Task conversations. Approval controls live inside each conversation.
library;

import 'dart:async';

import 'owner_workspace.dart';

import 'package:flutter/material.dart';

import 'package:omi/thoth/thoth_gateway.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/widgets/home_bottom_bar.dart';
import 'package:omi/utils/l10n_extensions.dart';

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
  String _group = 'mine';
  String _query = '';
  bool _search = false;
  bool _refreshing = false;

  String _inbox(Map t) {
    if (t['inbox'] is String) return t['inbox'];
    if (t['template'] == 'city.policy' || t['source'] == 'city') return 'city';
    if (t['legacy'] == true ||
        ['agent-eval', 'verification', 'owner-check'].contains(t['source']))
      return 'history';
    return 'mine';
  }

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _poll = Timer.periodic(
      const Duration(seconds: 6),
      (_) => unawaited(_refresh(quiet: true)),
    );
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh({bool quiet = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final res =
          await (widget.loadTasks ?? () => ThothGateway.call('tasks'))();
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
      if (mounted)
        setState(() {
          _offline = true;
          _loading = false;
        });
    } finally {
      _refreshing = false;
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

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    const groups = {'mine': 'Mine', 'city': 'Minecraft', 'history': 'History'};
    final query = _query.trim().toLowerCase();
    final visible = _tasks.where((task) {
      if (query.isNotEmpty) {
        return '${task['title']} ${task['request'] ?? ''}'
            .toLowerCase()
            .contains(query);
      }
      return _inbox(task) == _group;
    }).toList();
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        key: const Key('thoth_tasks_page'),
        padding: EdgeInsets.fromLTRB(14, 4, 14, homeChatBarClearance(context)),
        children: [
          Row(
            children: [
              Expanded(
                child: _search
                    ? TextField(
                        autofocus: true,
                        decoration: const InputDecoration(
                          hintText: 'Search all tasks',
                        ),
                        onChanged: (value) => setState(() => _query = value),
                      )
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final group in groups.entries)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  showCheckmark: false,
                                  label: Text(group.value),
                                  selected: _group == group.key,
                                  onSelected: (_) =>
                                      setState(() => _group = group.key),
                                ),
                              ),
                          ],
                        ),
                      ),
              ),
              // Keep Android's accessibility hit box separate from the filter chips.
              Semantics(
                container: true,
                child: IconButton(
                  icon: Icon(_search ? Icons.close : Icons.search),
                  tooltip: _search ? 'Close search' : 'Search tasks',
                  onPressed: () => setState(() {
                    _query = '';
                    _search = !_search;
                  }),
                ),
              ),
            ],
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_offline) Text(l10n.offline),
          if (!_loading && visible.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text(
                  query.isEmpty ? l10n.noTasksYet : 'No matching tasks',
                  style: OmiType.subhead.copyWith(
                    color: OmiColors.textSecondary,
                  ),
                ),
              ),
            ),
          for (final t in visible)
            ListTile(
              key: ValueKey('task-${t['id']}'),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 3,
              ),
              title: Text(
                '${t['title']}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              leading: Icon(switch (t['status']) {
                'done' => Icons.check_circle_outline,
                'pending_approval' || 'waiting' => Icons.rate_review_outlined,
                'failed' => Icons.error_outline,
                _ => Icons.forum_outlined,
              }, color: _statusColor('${t['status']}')),
              subtitle: Text(
                t['plan_issue'] != null
                    ? 'Review corrected plan'
                    : _statusLabel(context, '${t['status']}'),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await openTask(context, t);
                if (mounted) unawaited(_refresh(quiet: true));
              },
            ),
        ],
      ),
    );
  }
}
