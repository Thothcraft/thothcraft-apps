import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

/// Sends a WAV only to the configured local voice route, with a fresh owner
/// credential. Never forward audio or authorization through a redirect.
class BrainAudioClient extends http.BaseClient {
  BrainAudioClient(this._target, this._authorize, {http.Client? transport, this.saveToTimeline})
      : _transport = transport ?? http.Client();

  final bool Function()? saveToTimeline;
  final Uri _target;
  final Future<String> Function() _authorize;
  final http.Client _transport;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url != _target ||
        request.method != 'POST' ||
        !_target.hasAuthority ||
        !{'https', 'http'}.contains(_target.scheme) ||
        _target.userInfo.isNotEmpty ||
        _target.hasQuery ||
        _target.hasFragment ||
        !_target.path.endsWith('/v1/thoth/voice/transcribe')) {
      throw StateError('Invalid Edge Brain audio endpoint');
    }
    final header = await _authorize();
    if (header.trim().isEmpty) throw StateError('Sign in to transcribe');
    request.followRedirects = false;
    request.headers['Authorization'] = header;
    request.headers['Content-Type'] = 'audio/wav';
    if (saveToTimeline?.call() == true) {
      request.headers['X-Thoth-Timeline-Speech'] = const Uuid().v4();
    } else {
      request.headers.remove('X-Thoth-Timeline-Speech');
    }
    return _transport.send(request);
  }

  @override
  void close() => _transport.close();
}
