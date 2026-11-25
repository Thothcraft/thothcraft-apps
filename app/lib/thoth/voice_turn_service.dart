/// Earbud voice-chat loop: the node opens a voice session (buds double-tap,
/// or /api/v1/voice/open), the app hears it on the SSE stream, records one
/// utterance from the phone mic (VAD-segmented), POSTs it to
/// /api/v1/voice/turn, and plays the node's TTS reply — which routes to the
/// earbuds over their classic-BT audio link. While the session stays open it
/// keeps listening for the next utterance.
///
/// Lifecycle is owned by [RoomProvider]: it attaches when the node is
/// configured/reachable and detaches on dispose.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:omi/thoth/room_client.dart';
import 'package:omi/utils/logger.dart';

enum VoiceUiState { idle, listening, processing, speaking }

class VoiceTurnService extends ChangeNotifier {
  VoiceTurnService(this._client);

  final RoomClient _client;

  VoiceUiState state = VoiceUiState.idle;
  String lastTranscript = '';
  String lastReply = '';
  String? lastError;
  bool sessionOpen = false;
  int turns = 0;

  StreamSubscription<RoomEvent>? _sub;
  bool _running = false;
  bool _turnBusy = false;
  Timer? _reconnect;

  // ------------------------------------------------------------------ wiring

  /// Begin watching the node's SSE stream. Idempotent; safe to call again
  /// after the client/baseUrl changes (recreates the subscription).
  void start() {
    _reconnect?.cancel();
    if (_sub != null) return;
    _running = true;
    _subscribe();
  }

  void _subscribe() {
    _sub = _client.events(kinds: 'voice_session,voice_turn').listen(
      _onEvent,
      onError: (Object e) {
        Logger.debug('voice SSE error: $e');
        _scheduleReconnect();
      },
      onDone: _scheduleReconnect,
      cancelOnError: true,
    );
  }

  void _scheduleReconnect() {
    _sub?.cancel();
    _sub = null;
    if (!_running) return;
    _reconnect?.cancel();
    _reconnect = Timer(const Duration(seconds: 10), () {
      if (_running && _sub == null) _subscribe();
    });
  }

  Future<void> stop() async {
    _running = false;
    _reconnect?.cancel();
    await _sub?.cancel();
    _sub = null;
    sessionOpen = false;
    state = VoiceUiState.idle;
    notifyListeners();
  }

  void _onEvent(RoomEvent ev) {
    if (ev.kind == 'voice_turn') {
      turns = (ev.data['turns'] as num?)?.toInt() ?? turns;
      notifyListeners();
      return;
    }
    if (ev.kind != 'voice_session') return;
    final session = '${ev.data['session'] ?? ''}';
    if (session == 'open') {
      sessionOpen = true;
      notifyListeners();
      unawaited(_turnLoop());
    } else {
      sessionOpen = false;
      _set(VoiceUiState.idle);
    }
  }

  void _set(VoiceUiState s) {
    state = s;
    notifyListeners();
  }

  // -------------------------------------------------------------- turn loop

  /// While the node session is open: capture an utterance → POST the turn →
  /// play the reply → listen again. Exits when the session closes, the mic is
  /// idle for ~2 min, or the service stops.
  Future<void> _turnLoop() async {
    if (_turnBusy) return;
    _turnBusy = true;
    try {
      var mic = await Permission.microphone.request();
      if (!mic.isGranted) {
        lastError = 'microphone permission denied';
        _set(VoiceUiState.idle);
        return;
      }
      var idleDeadline = DateTime.now().add(const Duration(minutes: 2));
      while (_running && sessionOpen && DateTime.now().isBefore(idleDeadline)) {
        _set(VoiceUiState.listening);
        final wav = await _captureUtterance(idleDeadline);
        if (wav == null || !_running || !sessionOpen) break;
        _set(VoiceUiState.processing);
        try {
          final out = await _client.voiceTurn(base64Encode(wav), speak: true);
          lastTranscript = '${out['transcript'] ?? ''}';
          lastReply = '${out['reply'] ?? ''}';
          lastError = out['status'] == 'ok' ? null : '${out['stage']}: ${out['error']}';
          turns = (out['turns'] as num?)?.toInt() ?? turns;
          final audio = out['audio_b64'];
          if (audio is String && audio.isNotEmpty) {
            _set(VoiceUiState.speaking);
            await _playPcmWav(base64Decode(audio));
          }
          notifyListeners();
        } catch (e) {
          lastError = '$e';
          notifyListeners();
          break;
        }
        // Stay in the session while the user keeps talking.
        idleDeadline = DateTime.now().add(const Duration(minutes: 2));
      }
    } finally {
      _turnBusy = false;
      if (_running) _set(VoiceUiState.idle);
    }
  }

  /// Record until ~1.4 s of trailing silence (after speech begins) or a 12 s
  /// cap. Returns a 16 kHz mono pcm16 WAV, or null when nothing was said.
  Future<Uint8List?> _captureUtterance(DateTime deadline) async {
    final recorder = FlutterSoundRecorder();
    final pcm = BytesBuilder();
    var sawSpeech = false;
    var silenceStartedAt = DateTime.now();
    final hardStop = DateTime.now().add(const Duration(seconds: 12));
    final completer = Completer<void>();
    StreamController<Uint8List>? sink;

    int rms(Uint8List b) {
      var acc = 0.0;
      var n = 0;
      for (var i = 0; i + 1 < b.length; i += 2) {
        final s = (b[i] | (b[i + 1] << 8)).toSigned(16);
        acc += s * s;
        n++;
      }
      return n == 0 ? 0 : (acc / n).round();
    }

    try {
      await recorder.openRecorder();
      sink = StreamController<Uint8List>();
      final sub = sink.stream.listen((buf) {
        pcm.add(buf);
        final level = rms(buf);
        if (level > 500) {
          sawSpeech = true;
          silenceStartedAt = DateTime.now();
        } else if (sawSpeech &&
            DateTime.now().difference(silenceStartedAt) > const Duration(milliseconds: 1400)) {
          if (!completer.isCompleted) completer.complete();
        }
        if (DateTime.now().isAfter(hardStop) && !completer.isCompleted) {
          completer.complete();
        }
      });
      await recorder.startRecorder(
          toStream: sink.sink, codec: Codec.pcm16, numChannels: 1, sampleRate: 16000);
      while (!completer.isCompleted && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        if (!sessionOpen) break;
      }
      completer.complete();
      await sub.cancel();
    } catch (e) {
      Logger.debug('voice capture failed: $e');
      return null;
    } finally {
      try {
        await recorder.stopRecorder();
      } catch (_) {}
      try {
        await recorder.closeRecorder();
      } catch (_) {}
      await sink?.close();
    }
    final bytes = pcm.toBytes();
    if (!sawSpeech || bytes.length < 16000 * 2 ~/ 4) return null; // <250 ms of audio
    return _wavWrap(bytes);
  }

  Future<void> _playPcmWav(Uint8List wav) async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/thoth_voice_reply.wav');
    await f.writeAsBytes(wav, flush: true);
    final player = FlutterSoundPlayer();
    try {
      await player.openPlayer();
      await player.startPlayer(fromURI: f.path, whenFinished: () {});
      while (player.isPlaying) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    } catch (e) {
      Logger.debug('voice reply playback failed: $e');
    } finally {
      try {
        await player.stopPlayer();
        await player.closePlayer();
      } catch (_) {}
    }
  }

  /// Minimal RIFF/WAVE header for s16le mono audio.
  Uint8List _wavWrap(Uint8List pcm, {int sampleRate = 16000, int channels = 1}) {
    final byteRate = sampleRate * channels * 2;
    final blockAlign = channels * 2;
    final out = BytesBuilder()
      ..add('RIFF'.codeUnits)
      ..add(_u32(36 + pcm.length))
      ..add('WAVE'.codeUnits)
      ..add('fmt '.codeUnits)
      ..add(_u32(16))
      ..add(_u16(1))
      ..add(_u16(channels))
      ..add(_u32(sampleRate))
      ..add(_u32(byteRate))
      ..add(_u16(blockAlign))
      ..add(_u16(16))
      ..add('data'.codeUnits)
      ..add(_u32(pcm.length))
      ..add(pcm);
    return out.toBytes();
  }

  List<int> _u16(int v) => [v & 0xff, (v >> 8) & 0xff];
  List<int> _u32(int v) => [v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff];
}
