import 'package:omi/models/custom_stt_config.dart';
import 'package:omi/models/stt_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/services/sockets/brain_audio_client.dart';
import 'package:omi/services/sockets/transcription_polling_service.dart';
import 'package:omi/models/stt_response_schema.dart';

void main() {
  test('managed Brain routing survives restart without storing a bearer', () {
    const config = CustomSttConfig(provider: SttProvider.custom, identity: 'thoth:brain', requestType: 'raw_binary', sendRawAudioToOmi: false);
    final stored = CustomSttConfig.fromJson(config.toJson());
    expect(stored.sttConfigId, 'thoth:brain');
    expect(stored.headers, isNull);
    expect(stored.sendRawAudioToOmi, isFalse);
  });
  final target = Uri.parse('https://brain.test/v1/thoth/voice/transcribe');
  test('sends raw WAV with the current session, refuses redirects and accepts an empty result', () async {
    var generation = 0;
    final client = BrainAudioClient(target, () async => 'Bearer local-${++generation}',
        transport: MockClient((request) async {
      expect(request.url, target);
      expect(request.followRedirects, isFalse);
      expect(request.headers['Authorization'], 'Bearer local-$generation');
      expect(request.headers['Content-Type'], 'audio/wav');
      expect(request.bodyBytes, [82, 73, 70, 70]);
      return http.Response(generation == 1 ? '{"text":"hello"}' : '{"text":""}', 200);
    }));
    final provider = SchemaBasedSttProvider(apiUrl: target.toString(), schema: SttResponseSchema.simpleText,
        requestType: 'raw_binary', client: client);
    addTearDown(provider.dispose);
    final speech = await provider.transcribe(<int>[82, 73, 70, 70]);
    expect(speech?.segments.single.text, 'hello');
    final silence = await provider.transcribe(<int>[82, 73, 70, 70]);
    expect(silence?.segments ?? [], isEmpty);
    expect(generation, 2);
  });

  test('wrong origin or session change sends no audio', () async {
    var sent = false;
    final client = BrainAudioClient(target, () async => throw StateError('signed out'),
        transport: MockClient((_) async {
      sent = true;
      return http.Response('', 200);
    }));
    addTearDown(client.close);
    await expectLater(client.post(target.replace(host: 'elsewhere.test')), throwsStateError);
    await expectLater(client.post(target), throwsStateError);
    expect(sent, isFalse);
  });
  test('saving speech is opt-in and uses a fresh event ID for each clip', () async {
    var save = false;
    final ids = <String?>[];
    final client = BrainAudioClient(target, () async => 'Bearer test', saveToTimeline: () => save,
      transport: MockClient((request) async {
        ids.add(request.headers['X-Thoth-Timeline-Speech']);
        return http.Response('{"text":"sample"}', 200);
      }));
    addTearDown(client.close);
    await client.post(target);
    save = true;
    await client.post(target);
    await client.post(target);
    save = false;
    await client.post(target);
    expect(ids.first, isNull);
    expect(ids[1]?.length, 36);
    expect(ids[1], isNot(ids[2]));
    expect(ids.last, isNull);
  });
}
