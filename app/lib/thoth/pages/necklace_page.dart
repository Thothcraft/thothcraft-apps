/// Necklace device screen — the pendant's control surface.
///
/// - Connection / battery / firmware info for the paired pendant.
/// - Record controls: start, pause/resume, stop & process a conversation.
/// - Transcription target: Thothcraft cloud vs Room1's local whisper
///   (the node serves a whisper.cpp-compatible POST /inference).
/// - Double-tap: explains the pendant-button gestures and lets the user pick
///   what a double tap does (record / voice prompt).
/// - Fused IMU: watch+necklace activity prediction (see Watch screen).
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/env/env.dart';
import 'package:omi/models/custom_stt_config.dart';
import 'package:omi/models/stt_provider.dart';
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => context.read<RoomProvider>().refreshFleet());
  }

  bool get _room1SttActive {
    final cfg = SharedPreferencesUtil().customSttConfig;
    return cfg.provider == SttProvider.localWhisper;
  }

  Future<void> _setRoom1Stt(bool on) async {
    final prefs = SharedPreferencesUtil();
    if (on) {
      final room = context.read<RoomProvider>();
      // thoth-owned identity → RoomProvider._syncThothStt keeps refreshing
      // host/token, and falls back to the cloud route when room1 is away.
      await prefs.saveCustomSttConfig(CustomSttConfig(
        provider: SttProvider.localWhisper,
        host: room.host,
        port: room.port,
        headers: room.token.isNotEmpty ? {'Authorization': 'Bearer ${room.token}'} : null,
        audioFieldName: 'file',
        identity: 'thoth:room1',
      ));
      setState(() => _message = 'Conversations now transcribe on Room1 whisper');
    } else {
      final base = (Env.apiBaseUrl ?? '').replaceFirst(RegExp(r'/$'), '');
      final jwt = await getAuthHeader();
      if (base.isEmpty || jwt.isEmpty) {
        await prefs.saveCustomSttConfig(CustomSttConfig.defaultConfig);
      } else {
        await prefs.saveCustomSttConfig(CustomSttConfig(
          provider: SttProvider.custom,
          url: '$base/v1/chat/transcribe',
          headers: {'Authorization': jwt},
          audioFieldName: 'file',
          identity: 'thoth:brain',
        ));
      }
      setState(() => _message = 'Back to Thothcraft cloud transcription');
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final device = context.watch<DeviceProvider>();
    final capture = context.watch<CaptureProvider>();
    final room = context.watch<RoomProvider>();
    final necklace = device.connectedDevice;
    final connected = necklace != null && necklace.type != DeviceType.room1;
    final recording =
        capture.recordingState == RecordingState.deviceRecord || capture.recordingState == RecordingState.record;
    final paused = capture.isPaused;

    return Scaffold(
      appBar: AppBar(title: const Text('Necklace')),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.md),
        children: [
          _infoCard(device, connected),
          const SizedBox(height: OmiSpacing.md),
          _recordCard(capture, connected, recording, paused),
          const SizedBox(height: OmiSpacing.md),
          _sttCard(room),
          const SizedBox(height: OmiSpacing.md),
          _gestureCard(),
          const SizedBox(height: OmiSpacing.md),
          _wearModeCard(),
          const SizedBox(height: OmiSpacing.md),
          _fusionCard(),
          if (_message != null) ...[
            const SizedBox(height: OmiSpacing.sm),
            Text(_message!, style: OmiType.caption.copyWith(color: OmiColors.accent)),
          ],
        ],
      ),
    );
  }

  Widget _infoCard(DeviceProvider device, bool connected) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.circle, size: 10, color: connected ? OmiColors.success : OmiColors.danger),
            const SizedBox(width: OmiSpacing.sm),
            Expanded(
              child: Text(connected ? 'Connected' : 'Not connected', style: OmiType.title3),
            ),
            if (device.batteryLevel >= 0) Text('${device.batteryLevel}%', style: OmiType.caption),
          ]),
          if (device.pairedDevice != null)
            Padding(
              padding: const EdgeInsets.only(top: OmiSpacing.xs),
              child: Text(
                '${device.pairedDevice!.name}   fw ${device.pairedDevice!.firmwareRevision}',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _recordCard(CaptureProvider capture, bool connected, bool recording, bool paused) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Recording', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            recording
                ? (paused ? 'Paused — audio muted' : 'Recording — live transcription running')
                : 'Idle — start a session here or double-tap the pendant',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.sm),
          Wrap(spacing: 8, children: [
            if (!recording)
              FilledButton.icon(
                icon: const Icon(Icons.fiber_manual_record),
                label: const Text('Start recording'),
                onPressed: !connected
                    ? null
                    : () async {
                        try {
                          await capture.streamDeviceRecording(device: context.read<DeviceProvider>().connectedDevice);
                        } catch (e) {
                          setState(() => _message = 'Start failed: $e');
                        }
                      },
              )
            else ...[
              FilledButton.tonalIcon(
                icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                label: Text(paused ? 'Resume' : 'Pause'),
                onPressed: () async {
                  if (paused) {
                    await capture.resumeDeviceRecording();
                  } else {
                    await capture.pauseDeviceRecording();
                  }
                  setState(() {});
                },
              ),
              FilledButton.icon(
                icon: const Icon(Icons.stop),
                label: const Text('End & transcribe'),
                onPressed: () async {
                  try {
                    await capture.forceProcessingCurrentConversation();
                    setState(() => _message = 'Session ended — transcript processing');
                  } catch (e) {
                    setState(() => _message = 'End failed: $e');
                  }
                },
              ),
            ],
          ]),
        ]),
      ),
    );
  }

  Widget _sttCard(RoomProvider room) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Transcription target', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            'Audio can be transcribed by the Thothcraft cloud or by the '
            'faster-whisper service on Room1 (posts to its /inference).',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.sm),
          RadioGroup<bool>(
            groupValue: _room1SttActive,
            onChanged: (v) => v == null ? null : _setRoom1Stt(v),
            child: const Column(children: [
              RadioListTile<bool>(
                value: false,
                title: Text('Thothcraft cloud'),
                subtitle: Text('server-side pipeline, speaker profiles'),
                contentPadding: EdgeInsets.zero,
              ),
              RadioListTile<bool>(
                value: true,
                title: Text('Room1 local whisper'),
                subtitle: Text('private — audio never leaves the room'),
                contentPadding: EdgeInsets.zero,
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _gestureCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OmiSpacing.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Pendant button', style: OmiType.title3),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            'Double-tap the pendant button to start/stop a session — it '
            'begins transcribing immediately on the home page using the '
            'transcription target above. Configure under Settings → device '
            'actions.',
            style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
          ),
        ]),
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
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
            child: const Column(children: [
              RadioListTile<String>(
                value: 'necklace',
                title: Text('Necklace'),
                subtitle: Text('on the lanyard, chest height'),
                contentPadding: EdgeInsets.zero,
              ),
              RadioListTile<String>(
                value: 'wrist',
                title: Text('Wrist'),
                subtitle: Text('strapped like a watch, opposite the PineTime'),
                contentPadding: EdgeInsets.zero,
              ),
            ]),
          ),
        ]),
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
