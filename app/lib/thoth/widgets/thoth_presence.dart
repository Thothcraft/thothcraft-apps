import 'dart:async';
import 'package:flutter/material.dart';
import 'package:omi/thoth/thoth_gateway.dart';
import 'package:omi/thoth/voice_turn_service.dart';
import 'package:omi/thoth/watch_link.dart';

/// A projection of the Brain's state; no independent model or memory.
class ThothPresence extends StatefulWidget {
  const ThothPresence({super.key});
  @override
  State<ThothPresence> createState() => _ThothPresenceState();
}

class _ThothPresenceState extends State<ThothPresence> with WidgetsBindingObserver {
  final voice = VoiceTurnService.instance;
  Map<String, dynamic>? snapshot;
  Timer? timer;
  bool loading = false;
  bool foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(refresh());
    timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (foreground) unawaited(refresh());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) unawaited(refresh());
  }

  Future<void> refresh() async {
    if (loading) return;
    loading = true;
    try {
      final state = await ThothGateway.call('state');
      if (mounted) setState(() => snapshot = state);
    } catch (_) {
      if (mounted) setState(() => snapshot = null);
    } finally {
      loading = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = snapshot;
    final working = state?['working_context'] as Map?;
    final findings = (working?['recent_findings'] as List?) ?? const [];
    final active = (state?['runs'] as List? ?? const []).where((r) =>
      r is Map && (r['status'] == 'queued' || r['status'] == 'running')).length;
    final persona = state?['persona'] as Map?;
    final title = '${persona?['name'] ?? 'Thoth'} · ${state?['presence'] ?? 'offline'}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: ListenableBuilder(
          listenable: voice,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(snapshot == null ? Icons.circle_outlined : Icons.blur_on, size: 20),
                const SizedBox(width: 8),
                Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
                IconButton(onPressed: refresh, tooltip: 'Refresh Thoth', icon: const Icon(Icons.refresh, size: 18)),
                IconButton(
                  onPressed: voice.sessionOpen ? voice.interrupt : snapshot == null ? null : () => voice.open(),
                  tooltip: voice.sessionOpen ? 'Interrupt' : 'Talk to Thoth',
                  icon: Icon(voice.sessionOpen ? Icons.pause_circle_outline : Icons.mic_none),
                ),
                if (voice.sessionOpen) IconButton(onPressed: voice.close,
                  tooltip: 'End voice session', icon: const Icon(Icons.close)),
              ]),
              if (active > 0) Text('$active active tasks'),
              if (findings.isNotEmpty) ...[
                Text('${findings.first}', maxLines: 3, overflow: TextOverflow.ellipsis),
                if (WatchImuLink.instance.connected)
                  TextButton.icon(
                    icon: const Icon(Icons.watch_outlined, size: 16),
                    label: const Text('Send to watch'),
                    onPressed: () async {
                      try {
                        await WatchImuLink.instance.showThoth('${findings.first}');
                      } catch (_) {
                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Watch notification failed')));
                      }
                    },
                  ),
              ],
              if (voice.sessionOpen) ...[
                Text(voice.state.name),
                if (voice.lastTranscript.isNotEmpty) Text(voice.lastTranscript),
                if (voice.lastReply.isNotEmpty) Text(voice.lastReply),
              ],
              if (voice.lastError != null) Text(voice.lastError!),
            ],
          ),
        ),
      ),
    );
  }
}
