/// Earbuds device screen — the private voice+LLM surface.
///
/// - Link status (battery / ANC / TWS) from Room1's central BLE link.
/// - LLM settings that live in the node's memory.json: history window,
///   reply budget, temperature, memory-reflect toggle, persona line.
/// - Memory viewer: facts / people / preferences / summary + clear.
/// - Voice session: open/close + a text test box into assistant.chat.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/thoth/buds_link.dart';
import 'package:omi/thoth/pages/wearable_setup_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/thoth/voice_turn_service.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

class EarbudsPage extends StatefulWidget {
  const EarbudsPage({super.key});

  @override
  State<EarbudsPage> createState() => _EarbudsPageState();
}

class _EarbudsPageState extends State<EarbudsPage> {
  Map<String, dynamic> _memory = const {};
  Map<String, dynamic> _voice = const {};
  final _chatCtl = TextEditingController();
  final List<(String, String)> _chat = [];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : const {};

  /// Optimistic local echo while a settings slider drags — the value persists
  /// on release via [_saveSettings].
  void _settingLocal(String key, Object value) {
    final mem = _memory['settings'];
    final settings = mem is Map ? mem : <String, dynamic>{};
    settings[key] = value;
    setState(() => _memory = {..._memory, 'settings': settings});
  }

  Future<void> _refresh() async {
    final room = context.read<RoomProvider>();
    if (!room.isConfigured) return;
    try {
      final mem = await room.client.assistantMemory();
      final voice = await room.client.voiceStatus();
      if (mounted) {
        setState(() {
          _memory = mem;
          _voice = voice;
        });
      }
      await room.refreshFleet();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Map<String, dynamic>? _link(RoomProvider room) {
    final links = room.bleDevices['links'];
    if (links is! List) return null;
    for (final l in links) {
      if (l is Map && l['kind'] == 'earbuds') return _map(l);
    }
    return null;
  }

  Future<void> _saveSettings(Map<String, dynamic> patch) async {
    setState(() => _busy = true);
    try {
      final mem = await context.read<RoomProvider>().client.putAssistantMemory({'settings': patch});
      if (mounted) setState(() => _memory = mem);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendChat() async {
    final text = _chatCtl.text.trim();
    if (text.isEmpty) return;
    _chatCtl.clear();
    setState(() {
      _chat.add(('you', text));
      _busy = true;
    });
    try {
      final out = await context.read<RoomProvider>().client.assistantChat(text);
      if (mounted) setState(() => _chat.add(('thoth', '${out['text'] ?? out['error'] ?? '…'}')));
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _chat.add(('thoth', 'error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    final link = _link(room);
    final settings = _map(_memory['settings']);
    final session = _map(_voice['session']);
    return Scaffold(
      appBar: AppBar(title: const Text('Earbuds'), actions: [
        IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh),
      ]),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.md),
        children: [
          if (!room.isConfigured)
            Padding(
              padding: const EdgeInsets.only(bottom: OmiSpacing.md),
              child: Text(
                'No Room1 configured — the phone link still works; voice '
                'chat and assistant memory need the node.',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
              ),
            )
          else ...[
            _statusCard(link, room.connected),
            const SizedBox(height: OmiSpacing.md),
            ListenableBuilder(
              listenable: room.voice,
              builder: (ctx, _) => _voiceCard(session, room.voice),
            ),
            const SizedBox(height: OmiSpacing.md),
            _llmSettingsCard(settings),
            const SizedBox(height: OmiSpacing.md),
            _memoryCard(),
            const SizedBox(height: OmiSpacing.md),
            _chatCard(),
            const SizedBox(height: OmiSpacing.md),
          ],
          _phoneLinkCard(),
          if (_error != null) ...[
            const SizedBox(height: OmiSpacing.sm),
            Text(_error!, style: OmiType.caption.copyWith(color: OmiColors.danger)),
          ],
        ],
      ),
    );
  }

  // Phone-side buds link — the phone subscribes to the thoth.wear status/
  // gesture chars and relays observations to room1 (LAN or Brain relay),
  // so the buds stay linked when the node's BLE can't reach them.
  bool get _phoneLinked => BudsLink.instance.connected;

  Widget _phoneLinkCard() {
    final st = BudsLink.instance.lastStatus;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.circle, size: 10, color: _phoneLinked ? OmiColors.success : OmiColors.textSecondary),
            const SizedBox(width: OmiSpacing.sm),
            Expanded(child: Text('Phone link', style: OmiType.title3)),
          ]),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            _phoneLinked
                ? 'Linked through this phone — battery ${st?['battery_pct'] ?? '—'}%   '
                    'peer ${st?['peer_battery_pct'] ?? '—'}%   anc ${st?['anc_on'] == true ? 'on' : 'off'}'
                : 'Connect the buds to this phone over BLE — status and '
                    'gestures relay to the node without Room1 nearby.',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.md),
          if (!_phoneLinked)
            FilledButton.icon(
              icon: const Icon(Icons.link),
              label: const Text('Scan & connect'),
              onPressed: _busy ? null : _startPhoneLink,
            )
          else
            FilledButton.tonalIcon(
              icon: const Icon(Icons.link_off),
              label: const Text('Disconnect'),
              onPressed: () async {
                await BudsLink.instance.disconnect();
                if (mounted) setState(() {});
              },
            ),
        ]),
      ),
    );
  }

  Future<void> _startPhoneLink() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final buds = await BudsLink.instance.scan();
      if (!mounted) return;
      if (buds.isEmpty) throw StateError('no thothBuds nearby');
      BlePeripheral bud = buds.first;
      if (buds.length > 1) {
        final picked = await showModalBottomSheet<BlePeripheral>(
          context: context,
          builder: (ctx) => SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final b in buds)
                ListTile(
                  leading: const Icon(Icons.earbuds),
                  title: Text(b.name.isEmpty ? 'buds' : b.name),
                  subtitle: Text('${b.uuid}  ·  ${b.rssi} dBm'),
                  onTap: () => Navigator.of(ctx).pop(b),
                ),
            ]),
          ),
        );
        if (picked == null) return;
        bud = picked;
      }
      if (!mounted) return;
      await BudsLink.instance.connect(bud.uuid);
    } catch (e) {
      if (mounted) setState(() => _error = 'Link failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _statusCard(Map<String, dynamic>? link, bool roomConnected) {
    final st = _map(link?['last_status']);
    final info = _map(link?['info']);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.circle,
                size: 10, color: link?['connected'] == true ? OmiColors.success : OmiColors.textSecondary),
            const SizedBox(width: OmiSpacing.sm),
            Text(link?['connected'] == true ? 'Linked through Room1' : 'Not linked', style: OmiType.title3),
          ]),
          if (st.isNotEmpty || info.isNotEmpty) ...[
            const SizedBox(height: OmiSpacing.sm),
            Text(
              'battery ${st['battery_pct'] ?? '—'}%   peer ${st['peer_battery_pct'] ?? '—'}%'
              '   anc ${st['anc_on'] == true ? 'on' : 'off'}   fw ${info['firmware'] ?? '—'}',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
          ] else ...[
            const SizedBox(height: OmiSpacing.sm),
            Text(
              roomConnected
                  ? 'Enroll the buds on Room1 (BLE) — status, gestures, and session '
                      'feedback then flow through the node.'
                  : 'Room1 is unreachable — use the phone link below for now.',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
            if (roomConnected) ...[
              const SizedBox(height: OmiSpacing.sm),
              OutlinedButton.icon(
                icon: const Icon(Icons.link),
                label: const Text('Enroll on Room1'),
                onPressed: () => routeToPage(context, const WearableSetupPage(kind: 'earbuds', label: 'Earbuds')),
              ),
            ],
          ],
        ]),
      ),
    );
  }

  Widget _voiceCard(Map<String, dynamic> session, VoiceTurnService live) {
    final open = session.isNotEmpty || live.sessionOpen;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Voice chat', style: OmiType.title3)),
            FilledButton.tonal(
              onPressed: _busy
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      try {
                        if (open) {
                          await context.read<RoomProvider>().client.voiceClose();
                        } else {
                          await context.read<RoomProvider>().client.voiceOpen();
                        }
                        await _refresh();
                      } catch (e) {
                        if (mounted) setState(() => _error = '$e');
                      } finally {
                        if (mounted) setState(() => _busy = false);
                      }
                    },
              child: Text(open ? 'End session' : 'Open session'),
            ),
          ]),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            open
                ? 'Session live — speak; the node runs whisper → assistant → '
                    'piper and the reply plays in your ear.'
                : 'Double-tap an enrolled bud to start a voice session — or open one here.',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
          if (open) ...[
            const SizedBox(height: OmiSpacing.sm),
            Row(children: [
              Icon(
                switch (live.state) {
                  VoiceUiState.listening => Icons.mic,
                  VoiceUiState.processing => Icons.psychology,
                  VoiceUiState.speaking => Icons.volume_up,
                  VoiceUiState.idle => Icons.mic_off,
                },
                size: 16,
                color: live.state == VoiceUiState.idle ? OmiColors.textSecondary : OmiColors.accent,
              ),
              const SizedBox(width: OmiSpacing.xs),
              Text(live.state.name, style: OmiType.caption),
              const Spacer(),
              Text('turns: ${live.turns > 0 ? live.turns : session['turns'] ?? 0}', style: OmiType.caption),
            ]),
            if (live.lastTranscript.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: OmiSpacing.xs),
                child: Text('you: ${live.lastTranscript}', style: OmiType.footnote),
              ),
            if (live.lastReply.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child:
                    Text('thoth: ${live.lastReply}', style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
              ),
            if (live.lastError != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(live.lastError!, style: OmiType.caption.copyWith(color: OmiColors.danger)),
              ),
          ],
        ]),
      ),
    );
  }

  Widget _llmSettingsCard(Map<String, dynamic> settings) {
    final historyH = ((settings['history_s'] as num?)?.toDouble() ?? 3600) / 3600;
    final maxTokens = (settings['max_tokens'] as num?)?.toInt() ?? 300;
    final temp = (settings['temperature'] as num?)?.toDouble() ?? 0.6;
    final reflect = settings['reflect'] != false;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Assistant (local LLM)', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.sm),
          Row(children: [
            SizedBox(width: 140, child: Text('context history', style: OmiType.caption)),
            Expanded(
              child: Slider(
                value: historyH.clamp(0.25, 24.0),
                min: 0.25,
                max: 24,
                label: '${historyH.toStringAsFixed(1)} h',
                onChangeEnd: (v) => _saveSettings({'history_s': (v * 3600).round()}),
                onChanged: (v) => _settingLocal('history_s', (v * 3600).round()),
              ),
            ),
            SizedBox(width: 48, child: Text('${historyH.toStringAsFixed(1)}h', style: OmiType.caption)),
          ]),
          Row(children: [
            SizedBox(width: 140, child: Text('reply length', style: OmiType.caption)),
            Expanded(
              child: Slider(
                value: maxTokens.toDouble().clamp(64.0, 1024.0),
                min: 64,
                max: 1024,
                divisions: 15,
                label: '$maxTokens tokens',
                onChangeEnd: (v) => _saveSettings({'max_tokens': v.round()}),
                onChanged: (v) => _settingLocal('max_tokens', v.round()),
              ),
            ),
            SizedBox(width: 48, child: Text('$maxTokens', style: OmiType.caption)),
          ]),
          Row(children: [
            SizedBox(width: 140, child: Text('creativity', style: OmiType.caption)),
            Expanded(
              child: Slider(
                value: temp.clamp(0.0, 1.5),
                min: 0,
                max: 1.5,
                label: temp.toStringAsFixed(2),
                onChangeEnd: (v) => _saveSettings({'temperature': v}),
                onChanged: (v) => _settingLocal('temperature', v),
              ),
            ),
            SizedBox(width: 48, child: Text(temp.toStringAsFixed(2), style: OmiType.caption)),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('remember after each chat'),
            subtitle: Text('the LLM updates its memory file at the end of every exchange',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
            value: reflect,
            onChanged: (v) => _saveSettings({'reflect': v}),
          ),
          TextButton.icon(
            icon: const Icon(Icons.edit_note),
            label: const Text('Edit persona'),
            onPressed: () => _editPersona('${settings['persona'] ?? ''}'),
          ),
        ]),
      ),
    );
  }

  Future<void> _editPersona(String current) async {
    final ctl = TextEditingController(text: current);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Persona'),
        content: TextField(controller: ctl, maxLines: 4),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    if (v != null && v.isNotEmpty) await _saveSettings({'persona': v});
  }

  Widget _memoryCard() {
    final facts = _map(_memory['facts']);
    final people = _map(_memory['people']);
    final prefs = _map(_memory['preferences']);
    final summary = _memory['summary'];
    final history = (_memory['history'] as List?) ?? const [];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Memory (memory.json)', style: OmiType.title3)),
            TextButton(
              onPressed: () async {
                await context.read<RoomProvider>().client.clearAssistantMemory();
                await _refresh();
              },
              child: Text('Clear', style: TextStyle(color: OmiColors.danger)),
            ),
          ]),
          if (summary is String && summary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: OmiSpacing.sm),
              child: Text(summary, style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
            ),
          _kvSection('facts', facts),
          _kvSection('people', people),
          _kvSection('preferences', prefs),
          if (facts.isEmpty && people.isEmpty && prefs.isEmpty && (summary == null || summary == ''))
            Text('Nothing remembered yet — talk to the assistant.',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary)),
          if (history.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: OmiSpacing.xs),
              child: Text('${history.length} turns logged', style: OmiType.caption),
            ),
        ]),
      ),
    );
  }

  Widget _kvSection(String title, Map<String, dynamic> kv) {
    if (kv.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.sm),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: OmiType.caption.copyWith(fontWeight: FontWeight.w700)),
        for (final e in kv.entries)
          Padding(
            padding: const EdgeInsets.only(left: 8, top: 2),
            child: Text('${e.key}: ${e.value}', style: OmiType.footnote),
          ),
      ]),
    );
  }

  Widget _chatCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Try the assistant', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.sm),
          for (final (who, text) in _chat)
            Align(
              alignment: who == 'you' ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: who == 'you' ? OmiColors.accent.withValues(alpha: 0.2) : OmiColors.surface2,
                  borderRadius: OmiRadius.mdAll,
                ),
                child: Text(text, style: OmiType.footnote),
              ),
            ),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _chatCtl,
                decoration: const InputDecoration(hintText: 'message the local LLM…'),
                onSubmitted: (_) => _sendChat(),
              ),
            ),
            IconButton(icon: const Icon(Icons.send), onPressed: _busy ? null : _sendChat),
          ]),
        ]),
      ),
    );
  }
}
