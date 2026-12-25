/// Watch device screen — wrist IMU activity recognition.
///
/// - Link status from Room1's central link (InfiniTime/thothWatch).
/// - Calibration for the three core postures: stand / sit / sleep
///   (subset activity session on the node, then optional full walk/run).
/// - Live activity + posture prediction incl. the fused watch+necklace
///   result when both stream IMU windows.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/thoth/pages/calibration_page.dart';
import 'package:omi/thoth/pages/wearable_setup_page.dart';
import 'package:omi/thoth/pages/watch_imu_diagnostics_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/thoth/saved_ble_peers.dart';
import 'package:omi/thoth/watch_calibration.dart';
import 'package:omi/thoth/watch_dfu.dart';
import 'package:omi/thoth/watch_link.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

class WatchPage extends StatefulWidget {
  const WatchPage({super.key});

  @override
  State<WatchPage> createState() => _WatchPageState();
}

class _WatchPageState extends State<WatchPage> {
  String? _error;
  bool _busy = false;
  WatchPrediction? _prediction;
  StreamSubscription<WatchPrediction?>? _predSub;
  StreamSubscription<int>? _recSub;
  final _labelCtrl = TextEditingController(text: 'unworn');
  int _calMinutes = 1;
  Timer? _captureClock;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<RoomProvider>().refreshFleet();
      context.read<RoomProvider>().startPolling();
    });
    final cal = WatchCalibration.instance;
    cal.load();
    cal.startListening();
    _predSub = cal.predictionStream.listen((p) {
      if (mounted) setState(() => _prediction = p);
    });
    _captureClock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    _recSub = cal.recordProgress.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _predSub?.cancel();
    _recSub?.cancel();
    _captureClock?.cancel();
    _labelCtrl.dispose();
    context.read<RoomProvider>().stopPolling();
    super.dispose();
  }

  Map<String, dynamic> _map(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v) : const {};

  Map<String, dynamic>? _link(RoomProvider room) {
    final links = room.bleDevices['links'];
    if (links is! List) return null;
    for (final l in links) {
      if (l is Map && l['kind'] == 'watch') return _map(l);
    }
    return null;
  }

  Map<String, dynamic>? _activityFor(RoomProvider room, String subject) {
    final latest = room.taskModels['latest'];
    if (latest is! Map) return null;
    final v = latest['activity:$subject'];
    return v is Map ? _map(v) : null;
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    final link = _link(room);
    final cal = room.calibrationStatus;
    final sessionActive = cal['active'] == true && cal['kind'] == 'activity';
    final fused = _activityFor(room, 'fused');
    final subjects = <String>{
      for (final k in _map(room.taskModels['latest']).keys)
        if (k.startsWith('activity:')) k.substring(9),
    }..remove('fused');

    return Scaffold(
      appBar: AppBar(title: const Text('Watch')),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.md),
        children: [
          _phoneLinkCard(),
          const SizedBox(height: OmiSpacing.md),
          if (SavedBlePeers.watchId.isNotEmpty && !_phoneLinked)
            TextButton(
              onPressed: _busy
                  ? null
                  : () async {
                      await WatchImuLink.instance.unlink();
                      if (mounted) setState(() => _error = null);
                    },
              child: const Text('Forget saved watch'),
            ),
          _watchCalCard(),
          const SizedBox(height: OmiSpacing.md),
          if (room.connected && link != null) ...[
            _statusCard(link, room.connected),
            const SizedBox(height: OmiSpacing.md),
            _calibrateCard(room, sessionActive, cal),
            const SizedBox(height: OmiSpacing.md),
            _activityCard(fused, subjects, room),
            const SizedBox(height: OmiSpacing.md),
          ],
          if (_error != null)
            Text(
              _error!,
              style: OmiType.caption.copyWith(color: OmiColors.danger),
            ),
          _firmwareCard(),
        ],
      ),
    );
  }

  // Phone-side watch link — the phone subscribes to the watch's motion
  // char and forwards imu.window.v1 to room1 (LAN or Brain relay), so the
  // fused activity prediction keeps working when room1's BLE link can't
  // reach the watch.
  bool get _phoneLinked => WatchImuLink.instance.connected;

  Widget _phoneLinkCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.circle,
                  size: 10,
                  color: _phoneLinked
                      ? OmiColors.success
                      : OmiColors.textSecondary,
                ),
                const SizedBox(width: OmiSpacing.sm),
                Expanded(child: Text('Phone link', style: OmiType.title3)),
              ],
            ),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              _phoneLinked
                  ? 'Connected to this phone'
                  : SavedBlePeers.watchId.isNotEmpty
                  ? 'Saved watch offline. Keep it nearby to reconnect.'
                  : 'Keep your watch next to this phone and wake it to connect.',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
            const SizedBox(height: OmiSpacing.md),
            if (_phoneLinked) ...[
              Text(_livePredictionText(), style: OmiType.title3),
              if (WatchImuLink.instance.linkDiagnostic != null)
                Text(
                  WatchImuLink.instance.linkDiagnostic!,
                  style: OmiType.caption,
                ),
              ExpansionTile(
                title: const Text('Sensor details'),
                children: [
                  Text(
                    'Motion packets ${WatchImuLink.instance.receivedPackets} · Valid samples ${WatchImuLink.instance.usableSamples}',
                    style: OmiType.caption,
                  ),
                ],
              ),
            ],
            if (!_phoneLinked)
              FilledButton.icon(
                icon: const Icon(Icons.link),
                label: Text(
                  SavedBlePeers.watchId.isEmpty
                      ? 'Scan & connect'
                      : 'Reconnect watch',
                ),
                onPressed: _busy ? null : _startPhoneLink,
              )
            else ...[
              FilledButton.tonalIcon(
                icon: const Icon(Icons.link_off),
                label: const Text('Disconnect'),
                onPressed: () async {
                  await WatchImuLink.instance.disconnect();
                  if (mounted) setState(() {});
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _livePredictionText() {
    final calibration = WatchCalibration.instance;
    if (!calibration.hasRecentMotion) {
      return WatchImuLink.instance.linkDiagnostic == null
          ? 'Waiting for movement'
          : 'Motion data unavailable';
    }
    if (!calibration.hasCalibration)
      return 'Capture at least two labels to start predictions';
    if (calibration.unworn || _prediction?.label.toLowerCase() == 'unworn') {
      return 'Not worn';
    }
    final prediction = _prediction;
    return prediction == null
        ? 'Current posture uncertain'
        : 'Looks like ${prediction.label}';
  }

  Future<void> _startPhoneLink() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = SavedBlePeers.watchId;
      if (saved.isNotEmpty) {
        await WatchImuLink.instance.connect(saved);
        return;
      }
      final watches = await WatchDfu.instance.scan();
      if (!mounted) return;
      if (watches.isEmpty) {
        final savedWatch = SavedBlePeers.watchId;
        if (savedWatch.isEmpty) throw StateError('no InfiniTime watch nearby');
        await WatchImuLink.instance.connect(savedWatch);
        return;
      }
      BlePeripheral watch = watches.first;
      if (watches.length > 1) {
        final picked = await showModalBottomSheet<BlePeripheral>(
          context: context,
          builder: (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final w in watches)
                  ListTile(
                    leading: const Icon(Icons.watch),
                    title: Text(w.name.isEmpty ? 'watch' : w.name),
                    subtitle: Text('${w.uuid}  ·  ${w.rssi} dBm'),
                    onTap: () => Navigator.of(ctx).pop(w),
                  ),
              ],
            ),
          ),
        );
        if (picked == null) return;
        watch = picked;
      }
      if (!mounted) return;
      await WatchImuLink.instance.connect(watch.uuid);
    } catch (e) {
      if (mounted)
        setState(
          () => _error = e is TimeoutException
              ? 'The saved watch did not respond. Check its battery and keep it near your phone.'
              : 'Could not connect to the watch. Check Bluetooth and try again.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Record labeled captures for the phone-local posture predictor.
  Widget _watchCalCard() {
    final cal = WatchCalibration.instance;
    final recording = cal.recordingLabel != null;
    final counts = cal.sessionCounts;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('On-phone calibration', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              'Record each label a few times. For sitting, vary how you rest your wrist. '
              'For unworn, set the watch down in more than one orientation.',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
            const SizedBox(height: OmiSpacing.md),
            if (!recording) ...[
              Wrap(
                spacing: OmiSpacing.xs,
                children: [
                  for (final label in [
                    'unworn',
                    'sitting',
                    'standing',
                    'walking',
                  ])
                    ActionChip(
                      label: Text(label),
                      onPressed: () => setState(() => _labelCtrl.text = label),
                    ),
                ],
              ),
              const SizedBox(height: OmiSpacing.xs),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _labelCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Label',
                        isDense: true,
                        hintText: 'e.g. unworn, sitting, walking',
                      ),
                    ),
                  ),
                  const SizedBox(width: OmiSpacing.sm),
                  DropdownButton<int>(
                    value: _calMinutes,
                    items: const [
                      DropdownMenuItem(value: 1, child: Text('1 min')),
                      DropdownMenuItem(value: 2, child: Text('2 min')),
                      DropdownMenuItem(value: 5, child: Text('5 min')),
                      DropdownMenuItem(value: 10, child: Text('10 min')),
                    ],
                    onChanged: (v) => setState(() => _calMinutes = v ?? 1),
                  ),
                ],
              ),
              const SizedBox(height: OmiSpacing.sm),
              FilledButton.icon(
                icon: const Icon(Icons.fiber_manual_record),
                label: const Text('Start capture'),
                onPressed:
                    !_phoneLinked || !WatchCalibration.instance.hasRecentMotion
                    ? null
                    : () async {
                        try {
                          await cal.load();
                          if (!mounted) return;
                          cal.startRecording(
                            _labelCtrl.text,
                            duration: Duration(minutes: _calMinutes),
                          );
                          setState(() {});
                        } catch (e) {
                          setState(() => _error = '$e');
                        }
                      },
              ),
              if (cal.captureStatus case final status?) ...[
                const SizedBox(height: OmiSpacing.xs),
                Text(status, style: OmiType.caption),
              ],
              if (!_phoneLinked)
                Padding(
                  padding: const EdgeInsets.only(top: OmiSpacing.xs),
                  child: Text(
                    'Connect the phone link first — capture needs the live stream.',
                    style: OmiType.caption.copyWith(
                      color: OmiColors.textSecondary,
                    ),
                  ),
                ),
            ] else ...[
              Row(
                children: [
                  Icon(
                    Icons.fiber_manual_record,
                    size: 12,
                    color: OmiColors.danger,
                  ),
                  const SizedBox(width: OmiSpacing.xs),
                  Expanded(
                    child: Text(
                      'Recording "${cal.recordingLabel}" — ${cal.recordedWindows} windows'
                      '${cal.recordingUntil != null ? ' · ${(cal.recordingUntil!.difference(DateTime.now()).inSeconds).clamp(0, 9999)}s left' : ''}',
                      style: OmiType.caption,
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      await cal.stopRecording();
                      if (mounted) setState(() {});
                    },
                    child: const Text('Stop & save'),
                  ),
                ],
              ),
            ],
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.tune),
              title: const Text('Advanced IMU'),
              subtitle: const Text(
                'Live samples, match distances, and sensitivity',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await cal.load();
                if (!mounted) return;
                await Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const WatchImuDiagnosticsPage(),
                  ),
                );
              },
            ),
            if (counts.isNotEmpty) ...[
              const SizedBox(height: OmiSpacing.sm),
              for (final e in counts.entries)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${e.key} · ${cal.captureCount(e.key)} captures · ${e.value} windows',
                        style: OmiType.caption,
                      ),
                    ),
                    TextButton(
                      onPressed: recording
                          ? null
                          : () async {
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (context) => AlertDialog(
                                  title: Text('Delete ${e.key} captures?'),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, false),
                                      child: const Text('Cancel'),
                                    ),
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, true),
                                      child: const Text('Delete'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirmed != true || !mounted) return;
                              try {
                                await cal.deleteLabel(e.key);
                                if (mounted) setState(() {});
                              } catch (e) {
                                if (mounted) setState(() => _error = '$e');
                              }
                            },
                      child: const Text('Delete'),
                    ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _firmwareCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Firmware update', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              'Update your saved PineTime over Bluetooth. Charge it to at least '
              '50% and keep it near this phone until it restarts.',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
            const SizedBox(height: OmiSpacing.md),
            if (_dfuStage == null)
              FilledButton.icon(
                icon: const Icon(Icons.system_update_alt),
                label: const Text('Review watch update'),
                onPressed: _busy ? null : _startDfu,
              )
            else ...[
              LinearProgressIndicator(
                value: _dfuProgress > 0 ? _dfuProgress : null,
              ),
              const SizedBox(height: OmiSpacing.sm),
              Text(
                '$_dfuStage  ${(_dfuProgress * 100).clamp(0, 100).toStringAsFixed(0)}%',
                style: OmiType.caption,
              ),
            ],
          ],
        ),
      ),
    );
  }

  double _dfuProgress = 0;
  String? _dfuStage;

  Future<void> _startDfu() async {
    final saved = SavedBlePeers.watchId;
    if (saved.isEmpty) {
      setState(() => _error = 'Link your watch before updating it.');
      return;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Update your PineTime?'),
        content: Text(
          'Install Thothcraft 1.16.99 on $saved? The watch will restart. '
          'Keep the app open and the watch nearby. An interrupted update may require recovery.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Install update'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _dfuStage = 'Checking saved watch';
      _dfuProgress = 0;
    });
    try {
      await WatchDfu.instance.flash(
        saved,
        onProgress: (p, stage) {
          if (mounted) {
            setState(() {
              _dfuProgress = p;
              _dfuStage = stage;
            });
          }
        },
      );
    } catch (e) {
      if (mounted) setState(() => _error = 'DFU failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (_dfuProgress < 1.0) _dfuStage = null;
        });
      }
    }
  }

  Widget _statusCard(Map<String, dynamic>? link, bool roomConnected) {
    final st = _map(link?['last_status']);
    final info = _map(link?['info']);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.circle,
                  size: 10,
                  color: link?['connected'] == true
                      ? OmiColors.success
                      : OmiColors.textSecondary,
                ),
                const SizedBox(width: OmiSpacing.sm),
                Expanded(
                  child: Text(
                    link?['connected'] == true
                        ? 'Linked through Room1'
                        : 'Not linked to Room1',
                    style: OmiType.title3,
                  ),
                ),
              ],
            ),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              'fw ${info['firmware'] ?? '—'}   battery ${st['battery_pct'] ?? '—'}%   '
              'hr ${st['heart_rate'] ?? '—'} bpm',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
            if (link?['connected'] != true) ...[
              const SizedBox(height: OmiSpacing.xs),
              Text(
                roomConnected
                    ? 'Enroll the watch on Room1 (BLE) — it streams IMU windows the '
                          'activity model learns from.'
                    : 'Room1 is unreachable — use the phone link below for now.',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
              ),
              if (roomConnected) ...[
                const SizedBox(height: OmiSpacing.sm),
                OutlinedButton.icon(
                  icon: const Icon(Icons.link),
                  label: const Text('Enroll on Room1'),
                  onPressed: () => routeToPage(
                    context,
                    const WearableSetupPage(kind: 'watch', label: 'Watch'),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _calibrateCard(
    RoomProvider room,
    bool sessionActive,
    Map<String, dynamic> cal,
  ) {
    final steps = (cal['steps'] as List?) ?? const [];
    final current = cal['current'];
    final counts = _map(cal['counts']);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Activity recognition (stand · sit · sleep)',
              style: OmiType.title3,
            ),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              'Teach the watch+necklace IMU what each posture looks like. '
              'The node refines its rules and trains a small classifier.',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
            const SizedBox(height: OmiSpacing.md),
            if (!sessionActive)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Calibrate stand / sit / sleep'),
                    onPressed: _busy
                        ? null
                        : () => _run(
                            () => room.client.calibrationStart(
                              'activity',
                              steps: const ['standing', 'sitting', 'lying'],
                            ),
                          ),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => routeToPage(context, const CalibrationPage()),
                    child: const Text('Full calibration'),
                  ),
                ],
              )
            else ...[
              Text('Session running — move through:', style: OmiType.caption),
              const SizedBox(height: OmiSpacing.sm),
              for (final s in steps)
                if (s is Map)
                  Padding(
                    padding: const EdgeInsets.only(bottom: OmiSpacing.sm),
                    child: Row(
                      children: [
                        Icon(
                          current == s['label']
                              ? Icons.play_circle
                              : Icons.circle_outlined,
                          size: 18,
                          color: current == s['label']
                              ? OmiColors.success
                              : OmiColors.textSecondary,
                        ),
                        const SizedBox(width: OmiSpacing.sm),
                        Expanded(
                          child: Text('${s['label']}  (~${s['duration_s']}s)'),
                        ),
                        Text(
                          '${counts[s['label']] ?? 0}',
                          style: OmiType.caption,
                        ),
                        const SizedBox(width: OmiSpacing.sm),
                        if (current != s['label'])
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => _run(
                                    () => room.client.calibrationStep(
                                      '${s['label']}',
                                      'start',
                                    ),
                                  ),
                            child: const Text('start'),
                          )
                        else
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => _run(
                                    () => room.client.calibrationStep(
                                      '${s['label']}',
                                      'stop',
                                    ),
                                  ),
                            child: const Text('stop'),
                          ),
                      ],
                    ),
                  ),
              const SizedBox(height: OmiSpacing.sm),
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _run(room.client.calibrationFinish),
                child: const Text('Finish & train'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _activityCard(
    Map<String, dynamic>? fused,
    Set<String> subjects,
    RoomProvider room,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Live activity', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.sm),
            if (fused != null)
              _predRow('watch + necklace', fused)
            else
              Text(
                'Fused prediction appears when both watch and necklace stream.',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
              ),
            for (final s in subjects) _predRow(s, _activityFor(room, s)),
            if (subjects.isEmpty && fused == null)
              Padding(
                padding: const EdgeInsets.only(top: OmiSpacing.sm),
                child: Text(
                  'No IMU windows yet — wear the watch to stream motion.',
                  style: OmiType.caption.copyWith(
                    color: OmiColors.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _predRow(String subject, Map<String, dynamic>? pred) {
    if (pred == null) return const SizedBox.shrink();
    final conf = ((pred['confidence'] as num?) ?? 0) * 100;
    final meta = _map(pred['meta']);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(width: 120, child: Text(subject, style: OmiType.caption)),
          Expanded(child: Text('${pred['label'] ?? '—'}', style: OmiType.body)),
          Text(
            '${meta['posture'] ?? ''}  ${conf.toStringAsFixed(0)}%',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Future<void> _run(Future<Map<String, dynamic>> Function() fn) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await fn();
      if (mounted) await context.read<RoomProvider>().refresh();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}
