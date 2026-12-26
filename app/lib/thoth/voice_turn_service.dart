/// Phone audio gateway: sends ephemeral PCM to the owner's Edge Brain.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:omi/thoth/buds_link.dart';
import 'package:omi/thoth/room_client.dart';
import 'package:omi/thoth/thoth_gateway.dart';

enum VoiceUiState { idle, listening, processing, speaking }

class VoiceTurnService extends ChangeNotifier {
  VoiceTurnService._();
  static final VoiceTurnService instance = VoiceTurnService._();

  RoomClient? _client;
  StreamSubscription<RoomEvent>? _room;
  Timer? _retry, _heartbeat;
  WebSocket? _socket;
  FlutterSoundRecorder? _recorder;
  FlutterSoundPlayer? _player;
  StreamController<Uint8List>? _mic;
  StreamSubscription<Uint8List>? _samples;
  final Queue<Uint8List> _audio = Queue();
  final Queue<Uint8List> _preRoll = Queue();
  Completer<void>? _clip;
  bool _opening = false, _closing = false, _playing = false, _done = false;
  bool _speech = false, _interruptible = true;
  int _silence = 0, _duration = 0, _barge = 0;
  int _epoch = 0;

  VoiceUiState state = VoiceUiState.idle;
  String lastTranscript = '', lastReply = '';
  String? lastError;
  bool sessionOpen = false;
  int turns = 0;

  void attach(RoomClient? client) {
    if (identical(client, _client)) return;
    _room?.cancel();
    _room = null;
    _retry?.cancel();
    _client = client;
    if (client != null) _subscribe();
  }

  void _subscribe() {
    _room = _client?.events(kinds: 'voice_session,voice_turn').listen((event) {
      if (event.kind != 'voice_session' || BudsLink.instance.connected) return;
      if (event.data['session'] == 'open') {
        unawaited(open(source: 'mobile:room-buds'));
      } else {
        unawaited(close());
      }
    }, onError: (Object _) => _reconnect(), onDone: _reconnect, cancelOnError: true);
  }

  void _reconnect() {
    _room = null;
    _retry?.cancel();
    if (_client != null) _retry = Timer(const Duration(seconds: 10), _subscribe);
  }

  void _set(VoiceUiState value) {
    state = value;
    notifyListeners();
    unawaited(BudsLink.instance.setSessionState(value.name));
  }

  Future<void> open({String source = 'mobile'}) async {
    if (_opening || _closing || sessionOpen) return;
    _opening = true;
    lastTranscript = '';
    lastReply = '';
    lastError = null;
    final generation = ++_epoch;
    try {
      if (!(await Permission.microphone.request()).isGranted) {
        throw StateError('Microphone permission denied');
      }
      final info = await ThothGateway.call('voice/session', body: {'source': source});
      if (generation != _epoch) return;
      _interruptible = info['interruptible'] == true;
      final uri = ThothGateway.uri('voice/stream');
      _socket = await WebSocket.connect(uri.replace(
        scheme: uri.scheme == 'https' ? 'wss' : 'ws',
      ).toString()).timeout(const Duration(seconds: 10));
      final ready = Completer<void>();
      _socket!.listen((message) {
        if (generation != _epoch) return;
        try {
          final event = Map<String, dynamic>.from(jsonDecode(message as String) as Map);
          if (event['type'] == 'ready' && !ready.isCompleted) ready.complete();
          _onEvent(event);
        } catch (_) {
          lastError = 'Invalid voice frame';
          unawaited(close());
        }
      }, onError: (Object _) {
        if (!ready.isCompleted) ready.completeError(StateError('Voice connection failed'));
        if (generation == _epoch) unawaited(close());
      }, onDone: () {
        if (!ready.isCompleted) ready.completeError(StateError('Voice connection closed'));
        if (generation == _epoch) unawaited(close());
      });
      _socket!.add(jsonEncode({'ticket': info['ticket']}));
      await ready.future.timeout(const Duration(seconds: 8));
      if (generation != _epoch) return;
      _recorder = FlutterSoundRecorder();
      _player = FlutterSoundPlayer();
      await _recorder!.openRecorder();
      await _player!.openPlayer();
      if (generation != _epoch) return;
      _mic = StreamController<Uint8List>();
      _samples = _mic!.stream.listen(_capture);
      sessionOpen = true;
      lastError = null;
      lastReply = '';
      _set(VoiceUiState.listening);
      await _recorder!.startRecorder(toStream: _mic!.sink, codec: Codec.pcm16,
          numChannels: 1, sampleRate: 16000);
      _heartbeat = Timer.periodic(const Duration(seconds: 15), (_) {
        unawaited(BudsLink.instance.setSessionState(state.name));
      });
    } catch (_) {
      lastError = 'Unable to open Edge Brain voice session';
      await close();
    } finally {
      _opening = false;
      if (generation != _epoch && (_socket != null || _recorder != null)) await close();
      notifyListeners();
    }
  }

  void _command(String type) => _socket?.add(jsonEncode({'type': type}));

  void _send(Uint8List bytes) {
    for (var offset = 0; offset < bytes.length; offset += 32000) {
      final end = (offset + 32000).clamp(0, bytes.length).toInt();
      _socket?.add(Uint8List.sublistView(bytes, offset, end));
    }
  }

  void _capture(Uint8List bytes) {
    if (!sessionOpen || bytes.length.isOdd || bytes.isEmpty) return;
    var energy = 0.0;
    for (var i = 0; i < bytes.length; i += 2) {
      final sample = (bytes[i] | (bytes[i + 1] << 8)).toSigned(16);
      energy += sample * sample;
    }
    final voiced = energy / (bytes.length ~/ 2) > 500 * 500;
    final ms = (bytes.length * 1000 ~/ 32000);
    if (state != VoiceUiState.listening) {
      // Automatic barge-in only with a connected earbud route; tap is always available.
      _barge = voiced ? _barge + ms : 0;
      if (_interruptible && BudsLink.instance.connected && _barge >= 450) {
        _barge = 0;
        interrupt();
      } else {
        return;
      }
    }
    if (!_speech) {
      if (!voiced) {
        _preRoll.add(Uint8List.fromList(bytes));
        while (_preRoll.fold<int>(0, (total, b) => total + b.length) > 6400) {
          _preRoll.removeFirst();
        }
        return;
      }
      _speech = true;
      _duration = _silence = 0;
      for (final chunk in _preRoll) {
        _send(chunk);
      }
      _preRoll.clear();
      lastReply = '';
      lastTranscript = '';
    }
    _send(bytes);
    _duration += ms;
    _silence = voiced ? 0 : _silence + ms;
    if (_silence >= 1400 || _duration >= 55000) {
      _speech = false;
      _done = false;
      _command('commit');
      _set(VoiceUiState.processing);
    }
  }

  void _onEvent(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'transcript.partial':
      case 'transcript.final':
        lastTranscript = '${event['text'] ?? ''}';
        notifyListeners();
        break;
      case 'turn.delta':
        lastReply += '${event['text'] ?? ''}';
        notifyListeners();
        break;
      case 'audio':
        _audio.add(base64Decode(event['wav'] as String));
        unawaited(_play());
        break;
      case 'turn.done':
        turns++;
        lastReply = '${event['text'] ?? lastReply}';
        _done = true;
        if (!_playing && _audio.isEmpty) _set(VoiceUiState.listening);
        break;
      case 'speech.stop':
      case 'turn.interrupted':
        _haltPlayback();
        _set(VoiceUiState.listening);
        break;
      case 'silence':
        _set(VoiceUiState.listening);
        break;
      case 'voice.error':
      case 'turn.error':
        lastError = 'Edge Brain voice turn failed';
        _haltPlayback();
        _set(VoiceUiState.listening);
        break;
    }
  }

  Future<void> _play() async {
    if (_playing || _player == null) return;
    _playing = true;
    try {
      while (sessionOpen && _audio.isNotEmpty) {
        _set(VoiceUiState.speaking);
        final clip = _clip = Completer<void>();
        await _player!.startPlayer(fromDataBuffer: _audio.removeFirst(), codec: Codec.pcm16WAV,
            whenFinished: () { if (!clip.isCompleted) clip.complete(); });
        await clip.future.timeout(const Duration(seconds: 90));
        if (_clip != clip) break;
      }
    } catch (_) {
      lastError = 'Voice playback failed';
    } finally {
      _playing = false;
      if (sessionOpen && _done) _set(VoiceUiState.listening);
    }
  }

  void _haltPlayback() {
    _audio.clear();
    final clip = _clip;
    _clip = null;
    if (clip != null && !clip.isCompleted) clip.complete();
    final player = _player;
    if (player != null) unawaited(player.stopPlayer().then<void>((_) {}, onError: (Object _) {}));
  }

  void interrupt() {
    _command('interrupt');
    _haltPlayback();
    _speech = false;
    _preRoll.clear();
    _set(VoiceUiState.listening);
  }

  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    ++_epoch;
    sessionOpen = false;
    _heartbeat?.cancel();
    _haltPlayback();
    _speech = false;
    _preRoll.clear();
    try { await _samples?.cancel(); } catch (_) {}
    try { await _recorder?.stopRecorder(); } catch (_) {}
    try { await _recorder?.closeRecorder(); } catch (_) {}
    try { await _mic?.close(); } catch (_) {}
    try { await _player?.closePlayer(); } catch (_) {}
    try { await _socket?.close(); } catch (_) {}
    _samples = null; _recorder = null; _mic = null; _player = null; _socket = null;
    _closing = false;
    _set(VoiceUiState.idle);
  }

  Future<void> stop() async {
    attach(null);
    await close();
  }
}
