/// Room layout + indoor detection for Room1.
///
/// The radar sees the room as 3 sectors (left/middle/right) × 2 bands
/// (near/far). Here the user names each zone ("Desk", "Bed"...), sets the
/// room size, picks the presence model (incl. the frozen radar RF), and
/// watches live presence/zone. Saved as the node's `room/v1` document so
/// zone predictions carry the user's names everywhere (timeline, Brain).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/thoth/pages/calibration_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

const _zoneIds = ['L_FAR', 'M_FAR', 'R_FAR', 'L_NEAR', 'M_NEAR', 'R_NEAR'];

String zoneDefaultName(String id) {
  final side = {'L': 'Left', 'M': 'Middle', 'R': 'Right'}[id[0]]!;
  return '$side ${id.endsWith('NEAR') ? 'near' : 'far'}';
}

class RoomLayoutPage extends StatefulWidget {
  const RoomLayoutPage({super.key});

  @override
  State<RoomLayoutPage> createState() => _RoomLayoutPageState();
}

class _RoomLayoutPageState extends State<RoomLayoutPage> {
  final _name = TextEditingController(text: 'Room1');
  final _w = TextEditingController(text: '6.0');
  final _d = TextEditingController(text: '4.0');
  final Map<String, TextEditingController> _zones = {
    for (final id in _zoneIds) id: TextEditingController(),
  };
  Map<String, dynamic> _doc = const {};
  bool _loading = true;
  bool _saving = false;
  String? _message;
  Timer? _live;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final room = context.read<RoomProvider>();
    try {
      final doc = await room.client.room();
      _doc = doc;
      _name.text = '${doc['name'] ?? ''}'.isEmpty ? 'Room1' : '${doc['name']}';
      final dims = doc['dims'];
      if (dims is Map) {
        _w.text = '${dims['w'] ?? 6.0}';
        _d.text = '${dims['d'] ?? 4.0}';
      }
      for (final z in (doc['zones'] as List? ?? const [])) {
        if (z is Map && _zones.containsKey(z['id'])) _zones[z['id']]!.text = '${z['name'] ?? ''}';
      }
    } catch (e) {
      _message = 'Could not reach Room1: $e';
    }
    if (!mounted) return;
    setState(() => _loading = false);
    unawaited(room.refresh());
    _live = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(room.refresh()));
  }

  @override
  void dispose() {
    _live?.cancel();
    for (final c in [_name, _w, _d, ..._zones.values]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Zone rects in room-plan metres: Room1 sits centred on the front wall
  /// (z = 0), NEAR is the half of the room closest to it.
  List<Map<String, dynamic>> _zoneDocs(double w, double d) => [
        for (final id in _zoneIds)
          {
            'id': id,
            'name': _zones[id]!.text.trim().isEmpty ? zoneDefaultName(id) : _zones[id]!.text.trim(),
            'rect': [
              (('LMR'.indexOf(id[0])) + 0.5) * w / 3 - w / 2,
              id.endsWith('NEAR') ? d / 4 : 3 * d / 4,
              w / 3,
              d / 2,
            ],
          },
      ];

  Future<void> _save() async {
    final w = double.tryParse(_w.text) ?? 6.0;
    final d = double.tryParse(_d.text) ?? 4.0;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      final doc = Map<String, dynamic>.from(_doc)
        ..['name'] = _name.text.trim()
        ..['dims'] = {'w': w, 'd': d, 'h': (_doc['dims'] is Map ? _doc['dims']['h'] : null) ?? 2.6}
        ..['zones'] = _zoneDocs(w, d);
      _doc = await context.read<RoomProvider>().client.putRoom(doc);
      _message = 'Layout saved to Room1';
    } catch (e) {
      _message = 'Save failed: $e';
    }
    if (mounted) setState(() => _saving = false);
  }

  String _zoneName(String id) => _zones[id]!.text.trim().isEmpty ? zoneDefaultName(id) : _zones[id]!.text.trim();

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    final presence = room.latestFor('presence');
    final zone = room.latestFor('zone');
    final occupied = presence?['label'] == 'occupied';
    final liveZone = occupied ? '${zone?['label'] ?? ''}' : '';
    final presenceModels = room.modelsFor('presence');
    final activePresence = room.activeModelFor('presence');

    return Scaffold(
      appBar: AppBar(title: const Text('Room layout')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(OmiSpacing.md),
              children: [
                _LivePresence(presence: presence, liveZoneName: liveZone.isEmpty ? null : _zoneName(liveZone)),
                const SizedBox(height: OmiSpacing.md),
                Text('Room', style: OmiType.title3),
                const SizedBox(height: OmiSpacing.sm),
                TextField(controller: _name, decoration: const InputDecoration(labelText: 'Room name')),
                Row(children: [
                  Expanded(
                    child: TextField(
                        controller: _w,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Width (m)')),
                  ),
                  const SizedBox(width: OmiSpacing.md),
                  Expanded(
                    child: TextField(
                        controller: _d,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Depth (m)')),
                  ),
                ]),
                const SizedBox(height: OmiSpacing.lg),
                Text('Zones', style: OmiType.title3),
                const SizedBox(height: 4),
                Text('Room1 sits on the front wall. Name what is in each zone.',
                    style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                const SizedBox(height: OmiSpacing.sm),
                _ZoneGrid(zones: _zones, live: liveZone, onChanged: () => setState(() {})),
                const SizedBox(height: OmiSpacing.sm),
                Center(
                  child: Text('▲ Room1', style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
                ),
                const SizedBox(height: OmiSpacing.lg),
                if (presenceModels.isNotEmpty) ...[
                  Text('Presence model', style: OmiType.title3),
                  const SizedBox(height: OmiSpacing.sm),
                  Wrap(spacing: OmiSpacing.sm, children: [
                    for (final m in presenceModels)
                      ChoiceChip(
                        label: Text(_modelLabel(m)),
                        selected: m == activePresence,
                        onSelected: (_) => room.setModel('presence', m),
                      ),
                  ]),
                  const SizedBox(height: OmiSpacing.lg),
                ],
                FilledButton(
                  key: const Key('room_layout_save'),
                  onPressed: _saving ? null : _save,
                  child: Text(_saving ? 'Saving…' : 'Save layout'),
                ),
                const SizedBox(height: OmiSpacing.sm),
                OutlinedButton.icon(
                  icon: const Icon(Icons.tune),
                  label: const Text('Calibrate zones'),
                  onPressed: () => routeToPage(context, const CalibrationPage()),
                ),
                if (_message != null) ...[
                  const SizedBox(height: OmiSpacing.md),
                  Text(_message!, style: OmiType.footnote),
                ],
              ],
            ),
    );
  }
}

String _modelLabel(String id) => switch (id) {
      'presence-snr@1' => 'Radar SNR (light)',
      'presence-occ-hier@2' => 'Radar + Wi-Fi fusion',
      'presence-rf-radar@3' => 'Radar RF (trained, 99%)',
      _ => id,
    };

class _LivePresence extends StatelessWidget {
  const _LivePresence({required this.presence, required this.liveZoneName});

  final Map<String, dynamic>? presence;
  final String? liveZoneName;

  @override
  Widget build(BuildContext context) {
    final label = '${presence?['label'] ?? 'unknown'}';
    final conf = presence?['confidence'];
    final occupied = label == 'occupied';
    return Container(
      padding: const EdgeInsets.all(OmiSpacing.md),
      decoration: BoxDecoration(color: OmiColors.surface1, borderRadius: OmiRadius.lgAll),
      child: Row(children: [
        Icon(occupied ? Icons.person : Icons.person_outline,
            color: occupied ? OmiColors.success : OmiColors.textSecondary, size: 32),
        const SizedBox(width: OmiSpacing.md),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              occupied ? 'Someone is here${liveZoneName != null ? ' · $liveZoneName' : ''}' : 'Room is $label',
              style: OmiType.body.copyWith(fontWeight: FontWeight.w600),
            ),
            if (conf is num)
              Text('${(conf * 100).round()}% · ${_modelLabel('${presence?['model'] ?? ''}')}',
                  style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
          ]),
        ),
      ]),
    );
  }
}

class _ZoneGrid extends StatelessWidget {
  const _ZoneGrid({required this.zones, required this.live, required this.onChanged});

  final Map<String, TextEditingController> zones;
  final String live;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    Widget cell(String id) {
      final on = id == live;
      return Expanded(
        child: Container(
          margin: const EdgeInsets.all(3),
          padding: const EdgeInsets.all(OmiSpacing.sm),
          height: 84,
          decoration: BoxDecoration(
            color: on ? OmiColors.success.withValues(alpha: 0.25) : OmiColors.surface1,
            borderRadius: OmiRadius.mdAll,
            border: Border.all(color: on ? OmiColors.success : OmiColors.border),
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            TextField(
              key: Key('zone_name_$id'),
              controller: zones[id],
              textAlign: TextAlign.center,
              style: OmiType.footnote,
              onChanged: (_) => onChanged(),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: zoneDefaultName(id),
              ),
            ),
            if (on) Icon(Icons.person, size: 16, color: OmiColors.success),
          ]),
        ),
      );
    }

    return Column(children: [
      Row(children: [for (final id in _zoneIds.take(3)) cell(id)]),
      Row(children: [for (final id in _zoneIds.skip(3)) cell(id)]),
    ]);
  }
}
