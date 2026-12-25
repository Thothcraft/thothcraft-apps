import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/thoth/pages/thoth_tasks_page.dart';

Map<String, dynamic> task(
  String id,
  String status, {
  List<Map<String, dynamic>>? steps,
  int done = 0,
  int total = 2,
}) => {
  'id': id,
  'title': 'Task $id',
  'status': status,
  'created': 1700000000,
  'source': 'test',
  'params': <String, dynamic>{},
  'notes': <dynamic>[],
  'steps': steps ?? [],
  'progress': {'done': done, 'total': total},
  'mermaid': '',
};

void main() {
  Future<void> mount(WidgetTester tester, Map<String, dynamic> payload) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ThothTasksPage(loadTasks: () async => payload)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'personal tasks stay visible and review is inside the conversation',
    (tester) async {
      await mount(tester, {
        'tasks': [
          {...task('city', 'waiting'), 'template': 'city.policy'},
          {...task('diagnostic', 'done'), 'source': 'verification'},
          task('t1', 'pending_approval', done: 0, total: 3),
        ],
      });
      expect(find.text('Task t1'), findsOneWidget);
      expect(find.text('Needs approval'), findsOneWidget);
      expect(find.text('Task city'), findsNothing);
      expect(find.text('Task diagnostic'), findsNothing);
      expect(find.text('Approve and run'), findsNothing);
      await tester.tap(find.text('Minecraft'));
      await tester.pumpAndSettle();
      expect(find.text('Task city'), findsOneWidget);
      expect(find.text('Task t1'), findsNothing);
      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();
      expect(find.text('Task diagnostic'), findsOneWidget);
      await tester.tap(find.byTooltip('Search tasks'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 't1');
      await tester.pumpAndSettle();
      expect(find.text('Task t1'), findsOneWidget);
      expect(find.text('Task diagnostic'), findsNothing);
    },
  );

  testWidgets('waiting steps and decisions appear inside an opened task', (
    tester,
  ) async {
    await mount(tester, {
      'tasks': [
        task(
          't2',
          'waiting',
          steps: [
            {
              'id': 's1',
              'kind': 'approve',
              'status': 'waiting',
              'ask': 'Ship it?',
              'title': 'Gate',
            },
          ],
        ),
      ],
    });
    expect(find.text('Ship it?'), findsNothing);
    await tester.tap(find.text('Task t2'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Ship it?'), findsOneWidget);
    expect(find.text('Approve'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('task search has its own accessibility target', (tester) async {
    await mount(tester, {'tasks': []});
    final search = find.byIcon(Icons.search);
    expect(tester.getSemantics(search).rect.width, lessThanOrEqualTo(60));
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    final close = find.byIcon(Icons.close);
    expect(tester.getSemantics(close).rect.width, lessThanOrEqualTo(60));
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.text('Mine'), findsOneWidget);
  });

  testWidgets('empty queue shows the empty state', (tester) async {
    await mount(tester, {'tasks': []});
    expect(find.text('No Tasks Yet'), findsOneWidget);
  });
}
