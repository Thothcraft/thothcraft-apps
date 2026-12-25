import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:omi/thoth/presence.dart';
import 'package:omi/thoth/reality_check.dart';
import 'package:omi/thoth/thoth_gateway.dart';

Future<void> openTask(BuildContext context, Map<String, dynamic> task) =>
    Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => OwnerChat(task: task)));

class OwnerChat extends StatefulWidget {
  const OwnerChat({super.key, this.task});
  final Map<String, dynamic>? task;
  @override
  State<OwnerChat> createState() => _OwnerChatState();
}

class _OwnerChatState extends State<OwnerChat> {
  final input = TextEditingController();
  final scroll = ScrollController();
  Map<String, dynamic>? task;
  List<Map> turns = [];
  String? error, retryText, retryId;
  bool sending = false, loading = true, reading = false;
  Timer? timer;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    task = widget.task;
    unawaited(refresh());
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!sending && !reading && ModalRoute.of(context)?.isCurrent == true)
        unawaited(refresh());
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    final gen = ++generation;
    reading = true;
    try {
      if (task?['legacy'] == true) return;
      final res = await ThothGateway.call(
        task == null ? 'chat' : 'tasks/${task!['id']}',
      );
      if (!mounted || gen != generation) return;
      final follow =
          sending ||
          loading ||
          !scroll.hasClients ||
          scroll.position.extentAfter < 60;
      setState(() {
        if (task == null) {
          turns = (res['turns'] as List).whereType<Map>().toList();
        } else {
          task = res;
        }
        error = null;
      });
      if (follow && task == null)
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && scroll.hasClients)
            scroll.jumpTo(scroll.position.maxScrollExtent);
          // Variable-height messages update the estimated extent after layout.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && scroll.hasClients)
              scroll.jumpTo(scroll.position.maxScrollExtent);
          });
        });
    } catch (e) {
      if (mounted && gen == generation) setState(() => error = '$e');
    } finally {
      if (mounted && gen == generation)
        setState(() {
          loading = false;
          reading = false;
        });
    }
  }

  Future<void> send({
    String? action,
    Map? step,
    bool? approve,
    String? patch,
  }) async {
    if (sending) return;
    final text = input.text.trim();
    if (action == null && text.isEmpty) return;
    setState(() {
      sending = true;
      error = null;
      generation++;
      reading = false;
    });
    try {
      if (task == null) {
        if (retryText != text) {
          retryText = text;
          retryId = 'android-${DateTime.now().microsecondsSinceEpoch}';
        }
        await ThothGateway.call(
          'chat',
          body: {'text': text, 'source': 'android', 'turn_id': retryId},
        );
        retryText = null;
      } else {
        final waiting = (task!['steps'] as List)
            .whereType<Map>()
            .where(
              (s) =>
                  s['status'] == 'waiting' &&
                  ['agent', 'desktop'].contains(s['kind']),
            )
            .firstOrNull;
        final verb = action ?? (waiting == null ? 'augment' : 'answer');
        final target = step ?? (verb == 'answer' ? waiting : null);
        await ThothGateway.call(
          'tasks/${task!['id']}/control',
          body: {
            'action': verb,
            if (target != null) 'step': target['id'],
            if (approve != null) 'approve': approve,
            if (patch != null || action == null) 'text': patch ?? text,
          },
        );
      }
      if (!mounted) return;
      if (action == null) input.clear();
      await refresh();
    } catch (e) {
      if (mounted) setState(() => error = 'Could not send. $e');
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> edit(Map step) async {
    final values = <String, String>{
      for (final e in (step['spec'] as Map).entries)
        if (!e.key.toString().startsWith('_') && e.value is String)
          e.key.toString(): e.value as String,
    };
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit step'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final key in values.keys)
                TextFormField(
                  initialValue: values[key],
                  maxLines: null,
                  decoration: InputDecoration(labelText: key),
                  onChanged: (v) => values[key] = v,
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result == true && mounted)
      await send(
        action: 'modify',
        patch: jsonEncode({
          'steps': {step['id']: values},
        }),
      );
  }

  Widget bubble(String text, bool mine) => Align(
    alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
    child: Container(
      margin: const EdgeInsets.only(top: 8, bottom: 8),
      padding: const EdgeInsets.all(14),
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * .81,
      ),
      decoration: BoxDecoration(
        color: mine
            ? Theme.of(context).colorScheme.surfaceContainerHighest
            : null,
        borderRadius: BorderRadius.circular(18),
      ),
      child: SelectableText(text),
    ),
  );
  Widget controls(Map t) {
    final status = t['status'];
    final actions = <String, String>{
      if (t['plan_issue'] != null) 'replan': 'Review corrected plan',
      if (status == 'pending_approval' && t['plan_issue'] == null) 'launch': 'Approve and run',
      if (status == 'running' || status == 'queued') 'pause': 'Pause',
      if (status == 'paused') 'resume': 'Resume',
      if (status == 'failed') 'retry': 'Retry',
      if (!['done', 'cancelled', 'failed'].contains(status))
        'stop': 'Cancel task',
    };
    return Wrap(
      spacing: 10,
      children: [
        for (final a in actions.entries)
          if (a.key == 'launch' || a.key == 'replan')
            FilledButton(onPressed: sending ? null : () => send(action:a.key), child: Text(a.value))
          else
            TextButton(onPressed: sending ? null : () => send(action:a.key), child: Text(a.value)),
      ],
    );
  }

  List<Widget> detail(Map t) => [
    if (t['request'] is String) bubble(t['request'], true),
    if (t['plan_issue'] != null)
      bubble(t['plan_issue'], false)
    else
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(switch (t['status']) {
          'pending_approval' => 'Review the plan',
          'done' => 'Completed',
          'waiting' => 'Your input is needed',
          'cancelled' => 'Cancelled',
          _ => '${t['status']}'.replaceAll('_',' '),
        },style:Theme.of(context).textTheme.titleMedium),
      ),
    if (t['legacy'] == true) const Text('Archived run'),
    if (t['plan_issue'] == null)
    for (final s in (t['steps'] as List).whereType<Map>())
      Card(
        elevation:0,
        margin: const EdgeInsets.only(bottom: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side:BorderSide(color:Theme.of(context).dividerColor.withValues(alpha:.16))),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${s['title']}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (s['status'] != 'pending')
                Text('${s['status']}', style:Theme.of(context).textTheme.labelMedium),
              for (final e in (s['spec'] as Map? ?? {}).entries)
                if (!e.key.toString().startsWith('_') &&
                    e.value is String &&
                    e.value != '' && !['operation','target','filename'].contains(e.key))
                  Padding(padding:const EdgeInsets.only(top:8),
                    child:SelectableText('${e.value}')),
              for (final k in [
                if (s['status'] == 'waiting') 'ask',
                if (['running', 'queued', 'paused'].contains(s['status'])) 'progress',
                'output', 'verified',
              ])
                if ((s[k] ?? '') != '') SelectableText('${s[k]}'),
              if (t['status'] == 'waiting' &&
                  s['status'] == 'waiting' &&
                  s['kind'] == 'android' &&
                  Platform.isAndroid)
                PhoneActionCard(
                  action: s['spec']['operation'],
                  onConfirm: () => send(
                    action: 'confirm_android',
                    step: s,
                    patch: s['spec']['operation'],
                  ),
                ),
              if (s['kind'] != 'android' &&
                  s['status'] == 'pending' &&
                  [
                    'paused',
                    'pending_approval',
                    'waiting',
                  ].contains(t['status']) &&
                  (s['spec'] as Map? ?? {}).entries.any(
                    (e) =>
                        !e.key.toString().startsWith('_') && e.value is String,
                  ))
                TextButton(
                  onPressed: sending ? null : () => edit(s),
                  child: const Text('Edit step'),
                ),
              if (t['status'] == 'waiting' &&
                  s['status'] == 'waiting' &&
                  s['kind'] == 'approve')
                Wrap(
                  children: [
                    for (final yes in [true, false])
                      TextButton(
                        onPressed: sending
                            ? null
                            : () => send(
                                action: 'approve',
                                step: s,
                                approve: yes,
                              ),
                        child: Text(yes ? 'Approve' : 'Decline'),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    for (final n in (t['notes'] as List? ?? []).whereType<Map>())
      bubble('${n['text']}', true),
    if ((t['error'] ?? '') != '') Text('${t['error']}'),
    if (t['legacy'] != true) controls(t),
  ];
  @override
  Widget build(BuildContext context) {
    final t = task;
    return Scaffold(
      appBar: AppBar(
        title: Text(t?['title']?.toString() ?? 'Thoth'),
        actions: [
          IconButton(
            onPressed: sending ? null : refresh,
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (loading || sending) const LinearProgressIndicator(),
            if (error != null)
              Padding(padding: const EdgeInsets.all(12), child: Text(error!)),
            Expanded(
              child: ListView(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                children: [
                  if (t != null)
                    ...detail(t)
                  else ...[
                    if (!loading && turns.isEmpty)
                      const Text('Ask Thoth a question or describe a task.'),
                    for (final turn in turns) ...[
                      bubble('${turn['question']}', true),
                      bubble(
                        '${turn['answer'] == '' ? turn['status'] : turn['answer']}',
                        false,
                      ),
                      if (turn['task_id'] != null)
                        OutlinedButton.icon(
                          onPressed: () => openTask(context, {
                            'id': turn['task_id'],
                            'steps': [],
                            'title': 'Task',
                            'status': 'loading',
                            'legacy': false,
                          }),
                          icon: const Icon(Icons.arrow_forward),
                          label: const Text('Open task'),
                        ),
                    ],
                  ],
                ],
              ),
            ),
            if (t == null ||
                (t['legacy'] != true &&
                    ![
                      'done',
                      'cancelled',
                      'failed',
                      'loading',
                    ].contains(t['status'])))
              Padding(
                padding: const EdgeInsets.all(14),
                child: TextField(
                  controller: input,
                  enabled: !sending,
                  minLines: 1,
                  maxLines: 5,
                  decoration: InputDecoration(
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                    ),
                    hintText: t == null
                        ? 'Message Thoth'
                        : 'Answer or add instructions',
                    suffixIcon: IconButton(
                      tooltip: 'Send',
                      icon: const Icon(Icons.arrow_upward),
                      onPressed: sending ? null : () => send(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class DeviceDetails extends StatefulWidget {
  const DeviceDetails({super.key, this.device});
  final PresenceDevice? device;
  @override
  State<DeviceDetails> createState() => _DeviceDetailsState();
}

class _DeviceDetailsState extends State<DeviceDetails> {
  late Future<Map<String, dynamic>> data;
  @override
  void initState() {
    super.initState();
    data = load();
  }

  Future<Map<String, dynamic>> load() async {
    final d = widget.device;
    if (d != null) {
      final all = await fetchPresence();
      final now = all
          .where((v) => d.id != null ? v.id == d.id : v.name == d.name)
          .firstOrNull;
      return {
        'Status': now == null
            ? 'Unavailable'
            : now.online
            ? 'Online'
            : 'Offline',
        'Platform': d.platform,
        'Activity': now?.activity,
        'Last seen': now?.lastSeen,
        'Connection': now?.via,
        'Device ID': d.id,
      };
    }
    final m = await ThothGateway.call('dashboard');
    return {
      'Status': m['presence'],
      'Chat model': m['model'],
      'Memory enabled': m['memory_enabled'],
      'Mean chat time (24h)': m['chat_ms_24h'] == null
          ? 'No samples'
          : '${m['chat_ms_24h']} ms',
      'Measured turns (24h)': m['measured_turns_24h'],
      'Observations (24h)': m['observations_24h'],
      'Available memory': '${m['memory_available_mib']} MiB',
      'Free storage': '${m['disk_free_gib']} GiB',
      'CPU count': m['cpu_count'],
      'Load (1 min)': m['load_1m'],
      'Uptime': '${m['service_uptime_s']} s',
      for (final e in (m['tasks'] as Map).entries) 'Tasks · ${e.key}': e.value,
    };
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.device?.name ?? 'Edge Brain'),
      actions: [
        IconButton(
          tooltip: 'Refresh',
          icon: const Icon(Icons.refresh),
          onPressed: () => setState(() => data = load()),
        ),
      ],
    ),
    body: FutureBuilder<Map<String, dynamic>>(
      future: data,
      builder: (context, s) {
        if (s.hasError)
          return const Center(
            child: Text('Device unavailable. Refresh to retry.'),
          );
        if (!s.hasData) return const Center(child: CircularProgressIndicator());
        return ListView(
          children: [
            for (final e in s.data!.entries)
              if (e.value != null)
                ListTile(
                  title: Text(e.key),
                  subtitle: SelectableText('${e.value}'),
                ),
          ],
        );
      },
    ),
  );
}

class DreamPreferences extends StatefulWidget {
  const DreamPreferences({super.key});
  @override
  State<DreamPreferences> createState() => _DreamPreferencesState();
}

class _DreamPreferencesState extends State<DreamPreferences> {
  final service = RealityCheckService.instance;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      SwitchListTile(
        title: const Text('Dream reminders'),
        subtitle: const Text('Signature bell and watch prompt'),
        value: service.enabled,
        onChanged: (v) async {
          await service.setEnabled(v);
          if (mounted) setState(() {});
        },
      ),
      if (service.enabled)
        ListTile(
          title: const Text('Interval'),
          trailing: DropdownButton<int>(
            value: service.period.inMinutes,
            items: [
              for (final n in <int>{
                15,
                30,
                60,
                90,
                120,
                180,
                service.period.inMinutes,
              })
                DropdownMenuItem(value: n, child: Text('$n min')),
            ],
            onChanged: (n) async {
              if (n == null) return;
              await service.setPeriod(Duration(minutes: n));
              if (mounted) setState(() {});
            },
          ),
        ),
    ],
  );
}

const _control = MethodChannel('thothcraft/private-controls');

class PhonePermissions extends StatefulWidget {
  const PhonePermissions({super.key});
  @override
  State<PhonePermissions> createState() => _PhonePermissionsState();
}

class _PhonePermissionsState extends State<PhonePermissions>
    with WidgetsBindingObserver {
  Map<String, bool>? state;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) refresh();
  }

  Future<void> refresh() async {
    if (!Platform.isAndroid) return;
    try {
      final next = await _control.invokeMapMethod<String, bool>('status');
      if (mounted) setState(() => state = next);
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  Future<void> request(String name) async {
    try {
      await _control.invokeMethod<bool>(name);
      await refresh();
    } on PlatformException {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Check Android permissions.')),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (state == null) return const SizedBox.shrink();
    final lock = state!['lock'] == true;
    return ExpansionTile(
      title: const Text('Phone controls'),
      children: [
        ListTile(
          title: const Text('Home and recent apps'),
          subtitle: Text(
            state!['navigation'] == true
                ? 'Accessibility on'
                : 'Enable Thothcraft navigation in Accessibility',
          ),
          onTap: () => request('accessibility'),
        ),
        ListTile(
          title: const Text('Screen lock'),
          subtitle: Text(
            lock
                ? 'Tap to remove device administrator access'
                : 'Allow locking only after confirmation on this phone',
          ),
          trailing: Text(lock ? 'Remove' : 'Set up'),
          onTap: () => request(lock ? 'removeAdmin' : 'admin'),
        ),
      ],
    );
  }
}

class PhoneActionCard extends StatefulWidget {
  final String action;
  final Future<void> Function() onConfirm;
  const PhoneActionCard({
    super.key,
    required this.action,
    required this.onConfirm,
  });
  @override
  State<PhoneActionCard> createState() => _PhoneActionState();
}

class _PhoneActionState extends State<PhoneActionCard> {
  bool ran = false, busy = false;
  String? error;
  static const actions = {
    'home': 'Open Home',
    'recents': 'Show recent apps',
    'lock': 'Lock this phone',
  };
  Future<void> run() async {
    if (busy || !actions.containsKey(widget.action)) return;
    setState(() => busy = true);
    try {
      final ok = await _control.invokeMethod<bool>(widget.action);
      if (mounted)
        setState(() {
          ran = ok == true;
          error = ran ? null : 'Enable the required permission under Settings → Phone controls.';
        });
    } on MissingPluginException {
      if (mounted) setState(() => error = 'Requires the private Android app.');
    } on PlatformException {
      if (mounted) setState(() => error = 'Android did not allow this action.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (error != null) Text(error!),
      if (!ran)
        FilledButton(
          onPressed: busy ? null : run,
          child: Text(actions[widget.action] ?? 'Unsupported action'),
        ),
      if (ran)
        OutlinedButton(
          onPressed: widget.onConfirm,
          child: const Text('Confirm it worked'),
        ),
    ],
  );
}
