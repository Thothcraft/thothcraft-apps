import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/thoth/pages/file_index.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.thothcraft/file-index');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets(
    'indexes only a chosen folder, filters locally and clears the snapshot',
    (tester) async {
      final actions = <String>[];
      bool indexed = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments['owner'], 'fixture');
        actions.add(call.method);
        if (call.method == 'choose') {
          indexed = true;
          return true;
        }
        if (call.method == 'clear') {
          indexed = false;
          return null;
        }
        return {
          'updated': indexed ? 1 : 0,
          'count': indexed ? 2 : 0,
          'results': call.arguments['query'] == 'copper'
              ? ['Examples/copper-probe.txt']
              : [],
        };
      });
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: PhoneIndex(owner: 'fixture')),
        ),
      );
      await tester.pumpAndSettle();
      expect(actions, ['search']);
      await tester.tap(find.text('Choose folder'));
      await tester.pumpAndSettle();
      expect(find.text('2 files indexed'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'copper');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.text('Examples/copper-probe.txt'), findsOneWidget);
      await tester.tap(find.text('Clear index'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Choose folder'), findsOneWidget);
      expect(actions, [
        'search',
        'choose',
        'search',
        'search',
        'clear',
        'search',
      ]);
    },
  );

  testWidgets('reports rejected folder access and does not claim success', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'choose') throw PlatformException(code: 'denied');
      return {'updated': 0, 'count': 0, 'results': []};
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: PhoneIndex(owner: 'fixture')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose folder'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not read'), findsOneWidget);
    expect(find.text('Clear index'), findsNothing);
  });
}
