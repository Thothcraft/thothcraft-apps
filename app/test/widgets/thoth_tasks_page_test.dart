import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/thoth/pages/thoth_tasks_page.dart';

Map<String, dynamic> task(String id, String status,
        {List<Map<String, dynamic>>? steps, int done = 0, int total = 2}) =>
    {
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
        home: Scaffold(
          body: ThothTasksPage(loadTasks: () async => payload),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('pending approval offers approve & run and modify', (tester) async {
    await mount(tester, {
      'tasks': [task('t1', 'pending_approval', done: 0, total: 3)],
    });
    expect(find.text('Task t1'), findsOneWidget);
    expect(find.text('Needs approval'), findsOneWidget);
    expect(find.byKey(const Key('thoth_task_approve_run')), findsOneWidget);
    expect(find.byKey(const Key('thoth_task_modify')), findsOneWidget);
    expect(find.text('0 of 3 steps'), findsOneWidget);
  });

  testWidgets('waiting approval gate offers approve and reject', (tester) async {
    await mount(tester, {
      'tasks': [
        task('t2', 'waiting', steps: [
          {'id': 's1', 'kind': 'approve', 'status': 'waiting', 'ask': 'Ship it?', 'title': 'Gate'},
        ], done: 1, total: 2),
      ],
    });
    expect(find.text('Ship it?'), findsOneWidget);
    expect(find.byKey(const Key('thoth_task_gate_approve')), findsOneWidget);
    expect(find.byKey(const Key('thoth_task_gate_reject')), findsOneWidget);
  });

  testWidgets('empty queue shows the empty state', (tester) async {
    await mount(tester, {'tasks': []});
    expect(find.text('No Tasks Yet'), findsOneWidget);
  });
}
