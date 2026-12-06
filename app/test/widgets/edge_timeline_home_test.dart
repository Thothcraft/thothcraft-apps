import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/thoth/pages/edge_timeline_home.dart';

void main() {
  const first = '2026-12-06T15:00:00Z';
  const second = '2026-12-06T15:01:00Z';
  final timeline = {
    'minutes': [
      {'minute': second, 'status': 'missing', 'observations': []},
      {
        'minute': first,
        'status': 'observed',
        'observations': [
          {'id': 'radar-1', 'kind': 'radar', 'device': 'Room1', 'label': 'Occupied', 'ts': first},
        ],
      },
    ],
    'reports': [
      {'start': first, 'status': 'completed', 'summary': 'Radar observed room occupancy.'},
    ],
  };

  Future<void> mount(
    WidgetTester tester,
    Future<http.Response?> Function(DateTime? end) loader, {
    VoidCallback? onUnsupported,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EdgeTimelineHome(
            openConversations: () {},
            onUnsupported: onUnsupported ?? () {},
            loadTimeline: loader,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('selects a stored UTC minute and exposes its evidence and chat scope', (tester) async {
    await mount(tester, (_) async => http.Response(jsonEncode(timeline), 200));
    expect(find.text('Radar observed room occupancy.'), findsOneWidget);
    expect(find.text('Occupied'), findsNothing);

    await tester.tap(find.byKey(ValueKey(DateTime.parse(first))));
    await tester.pumpAndSettle();
    expect(find.text('Occupied'), findsOneWidget);
    expect(tester.widget<TextButton>(find.byKey(const Key('edge_timeline_chat'))).onPressed, isNotNull);

    await tester.tap(find.byKey(ValueKey(DateTime.parse(second))));
    await tester.pumpAndSettle();
    expect(find.text('Occupied'), findsNothing);
    expect(find.text('No Activity Yet'), findsOneWidget);
  });

  testWidgets('extends a selected minute to an interval and fetches earlier windows', (tester) async {
    final windows = <DateTime?>[];
    await mount(tester, (end) async {
      windows.add(end);
      return http.Response(jsonEncode(timeline), 200);
    });
    final firstCell = find.byKey(ValueKey(DateTime.parse(first)));
    final secondCell = find.byKey(ValueKey(DateTime.parse(second)));
    await tester.tap(firstCell);
    await tester.longPress(secondCell);
    await tester.pumpAndSettle();

    expect(find.text('Occupied'), findsOneWidget);
    expect(find.byKey(const Key('edge_timeline_chat')), findsOneWidget);
    expect(windows, [null]);

    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pumpAndSettle();
    expect(windows.last, isNotNull);
    expect(windows.last!.isUtc, isTrue);
    expect(windows.last!.second, 0);
    expect(find.byKey(const Key('edge_timeline_chat')), findsNothing);
  });

  testWidgets('a temporary failure offers retry without falling back to conversations', (tester) async {
    var requests = 0;
    var unsupported = false;
    await mount(
      tester,
      (_) async => ++requests == 1 ? http.Response('', 503) : http.Response(jsonEncode(timeline), 200),
      onUnsupported: () => unsupported = true,
    );

    expect(find.text('Offline'), findsOneWidget);
    expect(unsupported, isFalse);
    await tester.tap(find.text('Try Again'));
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('Radar observed room occupancy.'), findsOneWidget);
  });

  testWidgets('a backend without the timeline endpoint uses existing Home', (tester) async {
    var unsupported = false;
    await mount(tester, (_) async => http.Response('', 404), onUnsupported: () => unsupported = true);
    expect(unsupported, isTrue);
  });
}
