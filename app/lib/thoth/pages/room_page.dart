/// Room tab — Room1 node status, live presence/zone/activity predictions,
/// two-models-per-task switching, tasks, and the calibration entry point.
library;
import 'desk_map.dart';
import "localization_page.dart";

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:network_info_plus/network_info_plus.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/env/env.dart';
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
          DeskMap(room),
          if (!room.connected) ...[
            const SizedBox(height: OmiSpacing.md),
            _ReconnectCard(room: room),
          ],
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

/// BLE-first setup — the same "power on → it shows up → tap to connect"
/// flow the other devices use. The node advertises `room*`; tapping it
/// connects over GATT, reads where its API is (or provisions Wi-Fi first),
/// and links the Brain session — no address or password entry.
class _RoomSetupState extends State<_RoomSetup> {
  final _host = TextEditingController(text: 'room1.local');
  final _port = TextEditingController(text: '5000');
  final _token = TextEditingController();
  String? _error;
  bool _busy = false;
  bool _showManual = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<RoomProvider>().scanForRoom();
    });
  }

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
    final room = context.watch<RoomProvider>();
    return ListView(
      padding: const EdgeInsets.all(OmiSpacing.lg),
      children: [
        Text('Set up Room1', style: OmiType.title1),
        DeskMap(room),
        const SizedBox(height: OmiSpacing.sm),
        const Text(
          'Room1 runs sensing, local AI and tasks on your network. '
          'Keep it powered on and nearby — it appears here like the other devices.',
        ),
        const SizedBox(height: OmiSpacing.lg),
        _BleOnboard(room: room),
        const SizedBox(height: OmiSpacing.lg),
        ExpansionTile(
          initiallyExpanded: _showManual,
          onExpansionChanged: (v) => setState(() => _showManual = v),
          tilePadding: EdgeInsets.zero,
          title: Text('Advanced — manual address / token', style: OmiType.caption),
          children: [
            TextField(
              controller: _host,
              decoration: const InputDecoration(labelText: 'Room1 address', hintText: 'IP (e.g. 10.0.0.24)'),
            ),
            const SizedBox(height: OmiSpacing.sm),
            TextField(
              controller: _port,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Port'),
            ),
            const SizedBox(height: OmiSpacing.md),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                            await room.configure(_host.text, int.tryParse(_port.text) ?? 5000);
                            await room.linkBrain();
                          }),
                  child: const Text('Connect + link account'),
                ),
              ),
            ]),
            const SizedBox(height: OmiSpacing.md),
            TextField(
              controller: _token,
              obscureText: true,
              decoration: const InputDecoration(labelText: '…or paste node token'),
            ),
            const SizedBox(height: OmiSpacing.sm),
            TextButton(
              onPressed: _busy ? null : () => _run(() => room.setToken(_token.text)),
              child: const Text('Use token'),
            ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: OmiSpacing.md),
          Text(_error!, style: TextStyle(color: OmiColors.danger)),
        ],
      ],
    );
  }
}

/// The BLE onboarding surface: scan state, discovered nodes, and — when a
/// node isn't on Wi-Fi yet — the credential picker that provisions it.
class _BleOnboard extends StatefulWidget {
  const _BleOnboard({required this.room});
  final RoomProvider room;

  @override
  State<_BleOnboard> createState() => _BleOnboardState();
}

class _BleOnboardState extends State<_BleOnboard> {
  final _ssid = TextEditingController();
  final _psk = TextEditingController();
  bool _pskObscured = true;

  @override
  void initState() {
    super.initState();
    _prefillPhoneWifi();
  }

  Future<void> _prefillPhoneWifi() async {
    try {
      final name = await NetworkInfo().getWifiName();
      final ssid = name?.replaceAll('"', '').trim() ?? '';
      if (ssid.isNotEmpty && mounted && _ssid.text.isEmpty) {
        setState(() => _ssid.text = ssid);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    switch (room.onboardStage) {
      case 'scanning':
        return const _StageCard(
          icon: Icons.bluetooth_searching,
          title: 'Looking for room1…',
          trailing: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        );
      case 'connecting':
        return const _StageCard(
          icon: Icons.bluetooth_connected,
          title: 'Connecting…',
          trailing: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        );
      case 'provisioning':
        return _StageCard(
          icon: Icons.wifi,
          title: 'Joining Wi-Fi…',
          trailing: const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          child: _ProvisionStatus(status: room.bleProvisionStatus),
        );
      case 'linking':
        return const _StageCard(
          icon: Icons.link,
          title: 'Linking your account…',
          trailing: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        );
      case 'provision':
        return _ProvisionForm(
          networks: room.bleWifiNetworks,
          status: room.bleProvisionStatus,
          error: room.onboardError,
          ssid: _ssid,
          psk: _psk,
          obscured: _pskObscured,
          onToggleObscure: () => setState(() => _pskObscured = !_pskObscured),
          onJoin: () => room.provisionRoomWifi(_ssid.text.trim(), _psk.text),
        );
      default:
        // idle | found | done — show the scan results.
        return _ScanResults(room: room, onSelect: (p) => room.onboardBle(p));
    }
  }
}

class _StageCard extends StatelessWidget {
  const _StageCard({required this.icon, required this.title, this.trailing, this.child});
  final IconData icon;
  final String title;
  final Widget? trailing;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 18),
            const SizedBox(width: OmiSpacing.sm),
            Expanded(child: Text(title, style: OmiType.body)),
            if (trailing != null) trailing!,
          ]),
          if (child != null) ...[const SizedBox(height: OmiSpacing.sm), child!],
        ]),
      ),
    );
  }
}

class _ProvisionStatus extends StatelessWidget {
  const _ProvisionStatus({required this.status});
  final Map<String, dynamic> status;

  @override
  Widget build(BuildContext context) {
    final state = '${status['state'] ?? 'provisioning'}';
    final wifi = status['wifi'];
    final ssid = wifi is Map ? wifi['ssid'] : null;
    return Text(
      '$state${ssid != null ? '  ·  $ssid' : ''}',
      style: OmiType.caption,
    );
  }
}

class _ScanResults extends StatelessWidget {
  const _ScanResults({required this.room, required this.onSelect});
  final RoomProvider room;
  final void Function(BtDevice) onSelect;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Nearby', style: OmiType.title3)),
            IconButton(
              icon: const Icon(Icons.refresh, size: 18),
              onPressed: () => room.scanForRoom(),
            ),
          ]),
          if (room.discoveredRooms.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: OmiSpacing.sm),
              child: Text(
                room.onboardError ?? 'Nothing found — make sure room1 is powered on, then tap refresh.',
                style: OmiType.caption,
              ),
            ),
          for (final p in room.discoveredRooms)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.router),
              title: Text(p.name.isNotEmpty ? p.name : p.id),
              subtitle: Text('${p.rssi} dBm', style: OmiType.caption),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onSelect(p),
            ),
        ]),
      ),
    );
  }
}

class _ProvisionForm extends StatelessWidget {
  const _ProvisionForm({
    required this.networks,
    required this.status,
    required this.error,
    required this.ssid,
    required this.psk,
    required this.obscured,
    required this.onToggleObscure,
    required this.onJoin,
  });
  final List<dynamic> networks;
  final Map<String, dynamic> status;
  final String? error;
  final TextEditingController ssid;
  final TextEditingController psk;
  final bool obscured;
  final VoidCallback onToggleObscure;
  final VoidCallback onJoin;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Room1 needs Wi-Fi', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.xs),
          Text('Pick a network the room node can see:', style: OmiType.caption),
          const SizedBox(height: OmiSpacing.sm),
          for (final n in networks.take(8))
            if (n is Map)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.wifi, size: 18),
                title: Text('${n['ssid'] ?? ''}'),
                subtitle: Text('${n['signal'] ?? ''}  ·  ${n['security'] ?? ''}', style: OmiType.caption),
                onTap: () => ssid.text = '${n['ssid'] ?? ''}',
              ),
          TextField(
            controller: ssid,
            decoration: const InputDecoration(labelText: 'Network name (SSID)'),
          ),
          const SizedBox(height: OmiSpacing.sm),
          TextField(
            controller: psk,
            obscureText: obscured,
            decoration: InputDecoration(
              labelText: 'Password',
              suffixIcon: IconButton(
                icon: Icon(obscured ? Icons.visibility : Icons.visibility_off, size: 18),
                onPressed: onToggleObscure,
              ),
            ),
          ),
          const SizedBox(height: OmiSpacing.md),
          ListenableBuilder(
            listenable: ssid,
            builder: (_, __) => FilledButton.icon(
              onPressed: ssid.text.trim().isEmpty ? null : onJoin,
              icon: const Icon(Icons.wifi_lock, size: 18),
              label: const Text('Join Wi-Fi'),
            ),
          ),
          if (error != null) ...[
            const SizedBox(height: OmiSpacing.sm),
            Text(error!, style: TextStyle(color: OmiColors.danger)),
          ],
        ]),
      ),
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
            Text(room.usingRelay ? 'via Brain relay' : room.baseUrl, style: OmiType.title3),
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

/// Shown when the saved host is dead — a changed LAN IP is re-resolved by
/// the provider's fallback chain; if the node moved networks the user
/// re-onboards over BLE from here.
class _ReconnectCard extends StatelessWidget {
  const _ReconnectCard({required this.room});
  final RoomProvider room;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Room1 unreachable', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            'The node isn\'t answering at ${room.baseUrl}. If it moved to a '
            'different network, re-onboard it over BLE — power it on near this '
            'phone and it shows up in the scan.',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.md),
          Row(children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
              onPressed: () => room.refreshFleet(),
            ),
            const SizedBox(width: OmiSpacing.sm),
            FilledButton.icon(
              icon: const Icon(Icons.bluetooth_searching),
              label: const Text('Re-onboard over BLE'),
              onPressed: () => room.resetSetup(),
            ),
          ]),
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

/// STT/TTS/LLM run on the Edge Brain — the room node carries no inference
/// daemons — so this card probes the brain's AI routes and reports which are
/// served, rather than showing the node's (always empty) status table.
class _AiCard extends StatelessWidget {
  const _AiCard({required this.room});
  final RoomProvider room;

  static const _routes = {'stt': '/v1/chat/transcribe', 'tts': '/v1/chat/tts', 'llm': '/v1/chat'};

  /// A route answers 'served' on any response that isn't a 404 — an
  /// auth/method rejection (401/405/422) still proves the endpoint exists.
  static Future<Map<String, String>> _probe() async {
    final base = (Env.apiBaseUrl ?? '').replaceFirst(RegExp(r'/$'), '');
    if (base.isEmpty) return const {'brain': 'unreachable'};
    final auth = await getAuthHeader();
    Future<String> probe(String path, {bool head = false}) async {
      try {
        final res = await (head ? http.head : http.get)(
          Uri.parse('$base$path'),
          headers: {if (auth.isNotEmpty) 'Authorization': auth},
        ).timeout(const Duration(seconds: 4));
        return res.statusCode == 404 ? 'missing' : 'served';
      } catch (_) {
        return 'unreachable';
      }
    }

    final brain = await probe('/v1/health');
    final out = <String, String>{'brain': brain == 'served' ? 'up' : brain};
    if (brain == 'served') {
      for (final e in _routes.entries) {
        out[e.key] = await probe(e.value);
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Edge AI', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            'Speech, replies and the model are served by your Edge Brain.',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.sm),
          FutureBuilder<Map<String, String>>(
            future: _probe(),
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 4),
                  child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                );
              }
              final status = snap.data ?? const <String, String>{};
              Widget row(String name, String label) {
                final value = status[name] ?? (status['brain'] == 'up' ? '—' : 'unreachable');
                final bad = value != 'up' && value != 'served';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(children: [
                    SizedBox(width: 88, child: Text(name, style: OmiType.caption)),
                    Expanded(
                      child: Text(value,
                          style: OmiType.body.copyWith(color: bad ? OmiColors.danger : OmiColors.success)),
                    ),
                    if (label.isNotEmpty) Text(label, style: OmiType.caption),
                  ]),
                );
              }

              return Column(children: [
                row('brain', ''),
                for (final name in _routes.keys) row(name, ''),
              ]);
            },
          ),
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
          TextButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => LocalizationPage(room))), child: const Text('Radar position')),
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
