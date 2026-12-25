import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/thoth/pages/edge_timeline_home.dart';
import 'package:omi/thoth/widgets/day_timeline.dart';

void main() {
  final now = DateTime.now();
  final at = DateTime(now.year, now.month, now.day, now.hour, now.minute).subtract(const Duration(minutes: 2));
  final ts = at.toUtc().toIso8601String();
  final detail = jsonEncode({
    'label': 'occupied',
    'model': 'presence-snr@1',
    'snr_db': {'R': 7.912},
    'calibrated': true,
  });
  Map<String, dynamic> day() => {
        'minutes': [
          {
            'minute': ts,
            'status': 'observed',
            'observations': [
              {'id': 'node:1', 'kind': 'occupancy', 'device': 'Room1', 'label': 'Room occupied', 'ts': ts, 'detail': detail},
              {'id': 'w1', 'kind': 'digital', 'device': 'phone', 'label': 'Opened Maps', 'ts': ts},
              {'id': 'w2', 'kind': 'digital', 'device': 'laptop', 'label': 'Editing notes', 'ts': ts},
            ],
          },
        ],
        'reports': [],
      };

  Future<void> mount(WidgetTester tester, TimelineLoader loader, {VoidCallback? onUnsupported}) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EdgeTimelineHome(
            openConversations: () {},
            onUnsupported: onUnsupported ?? () {},
            loadTimeline: loader,
            showRoom: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders desktop lanes with one Digital row per device and expandable statistics', (tester) async {
    await mount(tester, (end, minutes) async => http.Response(jsonEncode(day()), 200));
    expect(find.text('Offline'), findsNothing);
    expect(find.text('Connected'), findsNothing);
    expect(find.byType(DayTimeline), findsOneWidget);
    expect(find.textContaining('Desk zoom'), findsNothing);
    expect(find.text('Occupancy'), findsOneWidget);
    expect(find.text('Digital · laptop'), findsOneWidget);
    expect(find.text('Digital · phone'), findsOneWidget);
    expect(find.text('Room occupied'), findsOneWidget);
    expect(find.text('snr db.R'), findsNothing);
    await tester.tap(find.text('Room occupied'));
    await tester.pumpAndSettle();
    expect(find.text('snr db.R'), findsOneWidget);
    expect(find.text('7.912'), findsOneWidget);
  });

  testWidgets('a temporary failure offers retry without falling back to conversations', (tester) async {
    var fail = true;
    var unsupported = false;
    await mount(tester, (end, minutes) async => fail ? null : http.Response(jsonEncode(day()), 200),
        onUnsupported: () => unsupported = true);
    expect(find.text('Offline'), findsOneWidget);
    expect(unsupported, isFalse);
    fail = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Offline'), findsNothing);
    expect(find.text('Connected'), findsNothing);
    expect(find.byType(DayTimeline), findsOneWidget);
    expect(find.textContaining('Desk zoom'), findsNothing);
    expect(find.text('Room occupied'), findsOneWidget);
  });

  testWidgets('a backend without the timeline endpoint uses existing Home', (tester) async {
    var unsupported = false;
    await mount(tester, (end, minutes) async => http.Response('', 404), onUnsupported: () => unsupported = true);
    expect(unsupported, isTrue);
  });

  test('lane mapping matches the desktop timeline', () {
    expect(laneFor('occupancy'), 'Occupancy');
    expect(laneFor('activity'), 'Activity');
    expect(laneFor('imu.window'), 'Physical');
    expect(laneFor('ble.rssi'), 'Physical');
    expect(laneFor('note.pin'), 'Pins');
    expect(laneFor('location'), 'Location');
    expect(laneFor('system'), 'System');
    expect(occupiedOf({'kind': 'occupancy', 'label': 'Room empty'}), isFalse);
    expect(occupiedOf({'kind': 'digital', 'label': 'Room empty'}), isNull);
  });

  test('day requests cover the day up to now in ≤1440-minute chunks', () {
    final start = DateTime(2026, 3, 10);
    final requests = dayRequests(start, DateTime(2026, 3, 11), DateTime(2026, 3, 10, 10, 30, 20));
    expect(requests, hasLength(1));
    expect(requests.single.minutes, 10 * 60 + 31);
    expect(requests.single.end.isUtc, isTrue);
    final full = dayRequests(start, DateTime(2026, 3, 11, 1), DateTime(2026, 4, 1));
    expect(full.map((r) => r.minutes).reduce((a, b) => a + b), 25 * 60);
    expect(full.every((r) => r.minutes <= 1440), isTrue);
  });

  test('JSON details flatten into statistics; plain text stays text', () {
    final stats = detailStats(jsonEncode({'decision': 'accepted', 'distance': 1.23456, 'axes': {'x_std_g': 0.0042}}))!;
    expect(stats.map((e) => '${e.key}=${e.value}'), ['decision=accepted', 'distance=1.235', 'axes.x std g=0.004']);
    expect(detailStats('motion 10.5Hz n=22'), isNull);
  });
}
