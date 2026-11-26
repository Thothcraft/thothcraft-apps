/// Wearable onboarding — watch and earbuds pair *through* Room1's BLE
/// central, not the phone. Room1's radio reports what it sees; the user
/// picks one of possibly several nearby candidates and it enrolls +
/// attaches as that device kind.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';

class WearableSetupPage extends StatefulWidget {
  const WearableSetupPage({super.key, required this.kind, required this.label});

  /// `watch` or `earbuds` — written to the enrollment record.
  final String kind;
  final String label;

  @override
  State<WearableSetupPage> createState() => _WearableSetupPageState();
}

class _WearableSetupPageState extends State<WearableSetupPage> {
  Timer? _poll;
  bool _enrolling = false;
  String? _error;

  /// Name hints per kind — the node's `seen_now.kind` is best-effort, so
  /// we also fuzzy-match advertised names.
  static const _hints = {
    'watch': ['infinitime', 'pinetime', 'watch'],
    'earbuds': ['pinebuds', 'gadpods', 'buds'],
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<RoomProvider>().refreshFleet();
      _poll = Timer.periodic(const Duration(seconds: 4),
          (_) => context.read<RoomProvider>().refreshFleet());
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  bool _matches(Map row) {
    final k = '${row['kind'] ?? ''}'.toLowerCase();
    if (k == widget.kind) return true;
    final n = '${row['name'] ?? ''}'.toLowerCase();
    return (_hints[widget.kind] ?? const []).any(n.contains);
  }

  Future<void> _enroll(Map row) async {
    setState(() {
      _enrolling = true;
      _error = null;
    });
    try {
      final room = context.read<RoomProvider>();
      final out = await room.client.bleEnroll(
        '${row['address'] ?? row['subject']}',
        kind: widget.kind,
        name: row['name'] as String?,
      );
      if (out['ok'] != true) {
        setState(() => _error = '${out['error'] ?? 'enroll failed'}');
      } else {
        await room.refreshFleet();
        if (mounted) Navigator.of(context).pop();
      }
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _enrolling = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    final ble = room.bleDevices;
    final seen = ble['seen_now'];
    final candidates = <Map>[
      if (seen is List)
        for (final r in seen)
          if (r is Map && r['enrolled'] != true && _matches(r)) r,
    ];
    final others = <Map>[
      if (seen is List)
        for (final r in seen)
          if (r is Map && r['enrolled'] != true && !_matches(r)) r,
    ];
    final links = ble['links'];
    final linked = links is List &&
        links.any((l) => l is Map && l['kind'] == widget.kind && l['connected'] == true);

    return Scaffold(
      appBar: AppBar(title: Text('Set up ${widget.label}')),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.lg),
        children: [
          Text(
            '${widget.label} pair through Room1 — keep them on and nearby. '
            'If several show up, pick yours.',
            style: OmiType.body,
          ),
          const SizedBox(height: OmiSpacing.lg),
          if (!room.isConfigured)
            Card(
              child: ListTile(
                leading: const Icon(Icons.router),
                title: const Text('Set up Room1 first'),
                subtitle: Text('${widget.label} onboard through the room node.',
                    style: OmiType.caption),
              ),
            )
          else ...[
            if (linked)
              Card(
                child: ListTile(
                  leading: Icon(Icons.check_circle, color: OmiColors.success),
                  title: const Text('Already linked'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).pop(),
                ),
              ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(OmiSpacing.md),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text('Nearby', style: OmiType.title3)),
                    const SizedBox(
                        width: 16, height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                  ]),
                  const SizedBox(height: OmiSpacing.sm),
                  if (candidates.isEmpty && others.isEmpty)
                    Text('Nothing seen yet — Room1 scans continuously.',
                        style: OmiType.caption),
                  for (final r in candidates) _CandidateRow(row: r, onTap: _enrolling ? null : () => _enroll(r), highlight: true),
                  if (others.isNotEmpty) ...[
                    const SizedBox(height: OmiSpacing.sm),
                    Text('Other devices', style: OmiType.caption),
                    for (final r in others) _CandidateRow(row: r, onTap: _enrolling ? null : () => _enroll(r), highlight: false),
                  ],
                  if (_enrolling)
                    const Padding(
                      padding: EdgeInsets.only(top: OmiSpacing.sm),
                      child: Text('Enrolling…', style: TextStyle(fontSize: 12)),
                    ),
                ]),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: OmiSpacing.md),
            Text(_error!, style: TextStyle(color: OmiColors.danger)),
          ],
        ],
      ),
    );
  }
}

class _CandidateRow extends StatelessWidget {
  const _CandidateRow({required this.row, required this.onTap, required this.highlight});
  final Map row;
  final VoidCallback? onTap;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final name = row['name'] as String?;
    final addr = '${row['address'] ?? row['subject'] ?? 'unknown'}';
    final rssi = row['rssi_dbm'];
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(highlight ? Icons.watch : Icons.bluetooth, size: 18),
      title: Text(name ?? 'Unnamed device'),
      subtitle: Text('$addr${rssi != null ? '  ·  $rssi dBm' : ''}',
          style: OmiType.caption),
      trailing: const Icon(Icons.link, size: 18),
      onTap: onTap,
    );
  }
}
