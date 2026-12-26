/// Necklace device screen — the pendant's control surface.
///
/// - Connection / battery / firmware info for the paired pendant.
/// - Record controls: start, pause/resume, stop & process a conversation.
/// - Display the actual transcription route selected by the app.
/// - Double-tap: explains the pendant-button gestures and lets the user pick
///   what a double tap does (record / voice prompt).
/// - Fused IMU: watch+necklace activity prediction (see Watch screen).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/utils/enums.dart';
import 'package:omi/thoth/pages/watch_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';

class NecklacePage extends StatefulWidget {
  const NecklacePage({super.key});

  @override
  State<NecklacePage> createState() => _NecklacePageState();
}

class _NecklacePageState extends State<NecklacePage> {
  String? _message;
  bool _reconnecting = false;
  bool _changing = false;
  CaptureProvider? _capture;
  Timer? _silence;
  final Stopwatch _lastPacket = Stopwatch();
  bool _receiving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final capture = context.read<CaptureProvider>();
    if (identical(_capture, capture)) return;
    _capture?.removeDeviceAudioListener(_packet);
    _clearAudio();
    _capture = capture;
    capture.addDeviceAudioListener(_packet);
  }

  void _clearAudio() {
    _silence?.cancel();
    _lastPacket.stop();
    _receiving = false;
  }

  void _packet(List<int> packet) {
    if (!mounted || packet.length < 4) return;
    _lastPacket..reset()..start();
    if (_receiving) return;
    setState(() => _receiving = true);
    // Track freshness only. Do not retain audio bytes or redraw for every packet.
    _silence = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_lastPacket.elapsed >= const Duration(seconds: 3)) {
        setState(_clearAudio);
      }
    });
  }

  @override
  void dispose() {
    _capture?.removeDeviceAudioListener(_packet);
    _clearAudio();
    super.dispose();
  }

  Future<void> _change(Future<void> Function() action) async {
    if (_changing) return;
    setState(() {
      _changing = true;
      _message = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted)
        setState(() => _message = 'Check the recording status and try again.');
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  String? _linkHint;

  Future<void> _reconnect(DeviceProvider provider) async {
    if (_reconnecting || !provider.hasRememberedDevice) return;
    setState(() {
      _reconnecting = true;
      _linkHint = null;
    });
    try {
      await provider.initiateConnection('necklace page', boundDeviceOnly: true);
    } catch (_) {
      // The native service will continue retrying when the pendant advertises.
    } finally {
      if (mounted) {
        setState(() {
          _reconnecting = false;
          _linkHint = 'Keep the necklace charged and near this phone. It will reconnect automatically.';
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => context.read<RoomProvider>().refreshFleet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final device = context.watch<DeviceProvider>();
    final capture = context.watch<CaptureProvider>();
    context.watch<RoomProvider>();
    final necklace = device.connectedDevice;
    final connected = necklace != null && necklace.type != DeviceType.room1;
    final source = capture.liveCaptureSource;
    final recording = source != null && source != 'phone';
    final paused =
        capture.isPaused || capture.recordingState == RecordingState.pause;

    return Scaffold(
      appBar: AppBar(title: const Text('Necklace')),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.md),
        children: [
          _infoCard(device, connected),
          const SizedBox(height: OmiSpacing.md),
          _recordCard(capture, connected, recording, paused),
          if (_message != null) Text(_message!, style: OmiType.caption),
          const SizedBox(height: OmiSpacing.md),
          _sttCard(),
          const SizedBox(height: OmiSpacing.md),
          _gestureCard(),
          const SizedBox(height: OmiSpacing.md),
          _wearModeCard(),
          const SizedBox(height: OmiSpacing.md),
          _fusionCard(),
        ],
      ),
    );
  }

  Widget _infoCard(DeviceProvider device, bool connected) {
    final remembered =
        device.capabilityNormalizedDevice ?? SharedPreferencesUtil().btDevice;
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
                  color: connected ? OmiColors.success : OmiColors.danger,
                ),
                const SizedBox(width: OmiSpacing.sm),
                Expanded(
                  child: Text(
                    connected ? 'Connected' : 'Not connected',
                    style: OmiType.title3,
                  ),
                ),
                if (connected && device.batteryLevel >= 0)
                  Text('${device.batteryLevel}%', style: OmiType.caption),
              ],
            ),
            if (remembered.id.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: OmiSpacing.xs),
                child: Text(
                  [
                    remembered.name,
                    if (remembered.firmwareRevision.isNotEmpty)
                      'Firmware ${remembered.firmwareRevision}',
                  ].join(' · '),
                  style: OmiType.caption.copyWith(
                    color: OmiColors.textSecondary,
                  ),
                ),
              ),
            if (!connected && device.hasRememberedDevice) ...[
              const SizedBox(height: OmiSpacing.sm),
              FilledButton.icon(
                icon: const Icon(Icons.bluetooth_searching),
                label: Text(
                  _reconnecting ? 'Connecting…' : 'Reconnect necklace',
                ),
                onPressed: _reconnecting ? null : () => _reconnect(device),
              ),
              if (_linkHint != null) Text(_linkHint!, style: OmiType.caption),
            ],
          ],
        ),
      ),
    );
  }

  Widget _recordCard(
    CaptureProvider capture,
    bool connected,
    bool recording,
    bool paused,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Recording', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              capture.liveCaptureSource == 'phone'
                  ? 'Phone microphone in use'
                  : recording
                  ? (paused
                        ? 'Paused — audio muted'
                        : connected && _receiving
                        ? 'Receiving audio from necklace'
                        : 'Waiting for microphone audio')
                  : 'Idle — start a session here or double-tap the pendant',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
            const SizedBox(height: OmiSpacing.sm),
            Wrap(
              spacing: 8,
              children: [
                if (!recording)
                  FilledButton.icon(
                    icon: const Icon(Icons.fiber_manual_record),
                    label: const Text('Start recording'),
                    onPressed:
                        !connected ||
                            _changing ||
                            capture.liveCaptureSource != null
                        ? null
                        : () => _change(() async {
                            final device = context
                                .read<DeviceProvider>()
                                .connectedDevice;
                            if (device == null) return;
                            _clearAudio();
                            await capture.streamDeviceRecording(device: device);
                            if (capture.isPaused &&
                                capture.liveCaptureSource != 'phone') {
                              await capture.resumeDeviceRecording();
                            }
                          }),
                  )
                else ...[
                  FilledButton.tonalIcon(
                    icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                    label: Text(paused ? 'Resume' : 'Pause'),
                    onPressed: _changing
                        ? null
                        : () => _change(
                            paused
                                ? capture.resumeDeviceRecording
                                : capture.pauseDeviceRecording,
                          ),
                  ),
                  FilledButton.icon(
                    icon: const Icon(Icons.stop),
                    label: const Text('End & transcribe'),
                    onPressed: _changing
                        ? null
                        : () => _change(() async {
                            try {
                              await capture
                                  .forceProcessingCurrentConversation();
                            } finally {
                              // Processing closes a conversation, not the BLE audio stream.
                              await capture.stopStreamDeviceRecording();
                            }
                          }),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sttCard() {
    final config = SharedPreferencesUtil().customSttConfig;
    final prefs = SharedPreferencesUtil();
    final uid = prefs.uid;
    final key = 'thoth.timelineSpeech.$uid';
    final linked = config.isEnabled && config.identity == 'thoth:brain';
    final custom =
        config.isEnabled && !(config.identity ?? '').startsWith('thoth:');
    if (linked && uid.isNotEmpty) {
      return Card(
        child: SwitchListTile(
          title: const Text('Save speech to Timeline'),
          subtitle: const Text('Whisper on your Edge Brain. Save recognized text from mobile recordings.'),
          value: prefs.getBool(key),
          onChanged: (value) {
            if (prefs.uid != uid) return;
            setState(() { prefs.saveBool(key, value); });
          },
        ),
      );
    }
    return Card(
      child: ListTile(
        leading: const Icon(Icons.graphic_eq),
        title: const Text('Transcription'),
        subtitle: Text(
          linked
              ? 'Whisper on your Edge Brain'
              : custom
              ? 'Using your custom transcription service'
              : 'Waiting for the Edge Brain transcription connection',
        ),
      ),
    );
  }

  Widget _gestureCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Pendant button', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              'Choose what a double tap does in Settings → Device actions.',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  // The pendant can strap to the wrist like a watch — wear mode changes
  // the imu.window.v1 subject so room1 calibrates each orientation
  // separately ('necklace' vs 'wrist').
  Widget _wearModeCard() {
    final mode = SharedPreferencesUtil().necklaceWearMode;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Wear mode', style: OmiType.title3),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              'How the pendant is worn — room1 learns a separate activity '
              'signature per position and fuses it with the watch on the '
              'other wrist.',
              style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
            ),
            RadioGroup<String>(
              groupValue: mode,
              onChanged: (v) {
                if (v == null) return;
                SharedPreferencesUtil().necklaceWearMode = v;
                setState(() {});
              },
              child: const Column(
                children: [
                  RadioListTile<String>(
                    value: 'necklace',
                    title: Text('Necklace'),
                    subtitle: Text('on the lanyard, chest height'),
                    contentPadding: EdgeInsets.zero,
                  ),
                  RadioListTile<String>(
                    value: 'wrist',
                    title: Text('Wrist'),
                    subtitle: Text(
                      'strapped like a watch, opposite the PineTime',
                    ),
                    contentPadding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fusionCard() {
    return Card(
      child: ListTile(
        leading: const Icon(Icons.merge_type),
        title: const Text('Watch + necklace IMU'),
        subtitle: const Text('fused activity detection — stand · sit · sleep'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => routeToPage(context, const WatchPage()),
      ),
    );
  }
}
