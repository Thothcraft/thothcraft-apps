import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/thoth/pages/owner_workspace.dart';

void main() {
  const channel = MethodChannel('thothcraft/private-controls');
  for (final granted in [false, true]) {
    testWidgets('Phone action with navigation permission $granted', (tester) async {
      final calls = <String>[];
      var confirmations = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return granted;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PhoneActionCard(
          action: 'recents',
          onConfirm: () async { confirmations++; },
        )),
      ));
      expect(calls, isEmpty);
      await tester.tap(find.text('Show recent apps'));
      await tester.pumpAndSettle();
      expect(calls, ['recents']);
      expect(confirmations, 0);
      if (granted) {
        await tester.tap(find.text('Confirm it worked'));
        await tester.pumpAndSettle();
        expect(confirmations, 1);
        expect(calls, ['recents']);
      } else {
        expect(find.textContaining('Enable the required permission'), findsOneWidget);
        expect(find.text('Confirm it worked'), findsNothing);
      }
    });
  }
}
