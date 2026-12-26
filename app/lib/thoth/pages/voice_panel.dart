import 'dart:async';

import 'package:flutter/material.dart';
import 'package:omi/thoth/voice_turn_service.dart';

class VoicePanel extends StatefulWidget {
  const VoicePanel({super.key});
  @override
  State<VoicePanel> createState() => _VoicePanelState();
}

class _VoicePanelState extends State<VoicePanel> with WidgetsBindingObserver {
  final voice = VoiceTurnService.instance;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(voice.open());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(voice.close());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && mounted) {
      unawaited(voice.close());
      if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ListenableBuilder(
        listenable: voice,
        builder: (context, _) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.graphic_eq),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Talk to Thoth',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 22),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  tooltip: 'End voice',
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Semantics(
              liveRegion: true,
              child: Text(
                voice.lastError != null
                    ? 'Voice unavailable. Check your microphone and Brain connection.'
                    : voice.sessionOpen
                    ? switch (voice.state) {
                        VoiceUiState.listening => 'Listening…',
                        VoiceUiState.processing => 'Thinking…',
                        VoiceUiState.speaking => 'Speaking…',
                        _ => 'Ready',
                      }
                    : 'Connecting…',
              ),
            ),
            if (voice.lastTranscript.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(voice.lastTranscript),
              ),
            if (voice.lastReply.isNotEmpty) Text(voice.lastReply),
            if (voice.state == VoiceUiState.speaking)
              TextButton(
                onPressed: voice.interrupt,
                child: const Text('Interrupt'),
              ),
            if (voice.lastError != null)
              TextButton(
                onPressed: () => voice.open(),
                child: const Text('Try again'),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('End conversation'),
            ),
          ],
        ),
      ),
    ),
  );
}
