import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zero_trust_tasks/app/action_intake.dart';
import 'package:zero_trust_tasks/l10n/l10n.dart';
import 'package:zero_trust_tasks/models/task.dart';
import 'package:zero_trust_tasks/models/task_list.dart';
import 'package:zt_actions/zt_actions.dart';

TaskList _list(String id, String name) => TaskList(
  id: id,
  name: name,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

void main() {
  group('the task "add a task" asks for', () {
    final now = DateTime(2026, 12, 9, 15, 30);

    test('a day and a time', () {
      final t = actionTaskDraft({
        'title': ' Call the dentist ',
        'date': '2026-12-11',
        'time': '09:15',
      }, now: now);
      expect(t.title, 'Call the dentist');
      expect(t.dueDate, DateTime(2026, 12, 11, 9, 15));
      expect(t.listId, isNull);
    });

    test('a day alone is a day-only due date', () {
      expect(
        actionTaskDraft({'title': 'x', 'date': '2026-12-11'}, now: now).dueDate,
        DateTime(2026, 12, 11),
      );
    });

    test('a time alone is today, or tomorrow when it has passed', () {
      expect(
        actionTaskDraft({'title': 'x', 'time': '18:00'}, now: now).dueDate,
        DateTime(2026, 12, 9, 18),
      );
      expect(
        actionTaskDraft({'title': 'x', 'time': '08:00'}, now: now).dueDate,
        DateTime(2026, 12, 10, 8),
      );
    });

    test('a list is used only when the person has one of that name', () {
      final lists = [_list('default', 'My tasks'), _list('l1', 'Shopping')];
      expect(
        actionTaskDraft({
          'title': 'Milk',
          'list': 'shopping ',
        }, lists: lists).listId,
        'l1',
      );
      expect(
        actionTaskDraft({'title': 'Milk', 'list': 'Work'}, lists: lists).listId,
        isNull,
      );
      expect(
        actionTaskDraft({
          'title': 'Milk',
          'list': 'my tasks',
        }, lists: lists).listId,
        isNull,
      );
    });
  });

  group('the tasks "mark X done" can mean', () {
    final milk = Task.create(title: 'Buy milk');
    final milkAgain = Task.create(title: 'Buy milk and bread');
    final done = Task.create(title: 'Buy milk').copyWith(isCompleted: true);
    final archived = Task.create(title: 'buy milk').copyWith(isArchived: true);
    final all = [milk, milkAgain, done, archived];

    test('the exact name wins, whatever the capitals', () {
      expect(tasksNamed('buy MILK', all), [milk]);
    });

    test('otherwise the ones that hold it; done and archived never', () {
      expect(tasksNamed('milk', all), [milk, milkAgain]);
      expect(tasksNamed('bread', all), [milkAgain]);
      expect(tasksNamed('rent', all), isEmpty);
      expect(tasksNamed('  ', all), isEmpty);
    });
  });

  group('an action from ZT Assist', () {
    late List<Task> edited;
    late List<String> completed;
    var saves = true;

    Future<ZtActionResult> run(
      WidgetTester tester,
      ZtActionCall call, {
      List<Task> tasks = const [],
      Locale locale = const Locale('en'),
      Future<void> Function()? during,
    }) async {
      edited = [];
      completed = [];
      tester.view.physicalSize = const Size(360 * 3, 740 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: ZtTheme.light(),
          locale: locale,
          supportedLocales: ZtLanguages.supported,
          localizationsDelegates: const [
            AppL10n.delegate,
            ...ZtLanguages.delegates,
          ],
          home: const Scaffold(),
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(Scaffold));
      final running = runTaskAction(
        context,
        call,
        tasks: tasks,
        lists: const [],
        openEditor: (draft) async {
          edited.add(draft);
          return saves;
        },
        complete: (id) async => completed.add(id),
      );
      await tester.pumpAndSettle();
      await during?.call();
      return running;
    }

    testWidgets('add: the editor opens filled in; saved is done', (
      tester,
    ) async {
      saves = true;
      final result = await run(
        tester,
        const ZtActionCall(
          id: 'a',
          action: 'tasks.add',
          values: {'title': 'Buy milk', 'date': '2027-01-05'},
        ),
      );
      expect(result.status, ZtActionStatus.done);
      expect(edited.single.title, 'Buy milk');
      expect(edited.single.dueDate, DateTime(2027, 1, 5));
    });

    testWidgets('add: closing the editor without saving is cancelled', (
      tester,
    ) async {
      saves = false;
      final result = await run(
        tester,
        const ZtActionCall(
          id: 'a',
          action: 'tasks.add',
          values: {'title': 'x'},
        ),
      );
      expect(result.status, ZtActionStatus.cancelled);
    });

    testWidgets('a wrong day is dropped, not trusted', (tester) async {
      saves = true;
      await run(
        tester,
        const ZtActionCall(
          id: 'a',
          action: 'tasks.add',
          values: {'title': 'x', 'date': '2027-02-30', 'time': '25:00'},
        ),
      );
      expect(edited.single.dueDate, isNull);
    });

    testWidgets('no name, an unknown action or a newer contract', (
      tester,
    ) async {
      final none = await run(
        tester,
        const ZtActionCall(
          id: 'a',
          action: 'tasks.add',
          values: {'title': ' '},
        ),
      );
      expect(none.status, ZtActionStatus.rejected);
      expect(none.message, 'The task has no name.');
      final other = await run(
        tester,
        const ZtActionCall(
          id: 'a',
          action: 'notes.add',
          values: {'title': 'x'},
        ),
      );
      expect(other.status, ZtActionStatus.needsUpdate);
      final newer = await run(
        tester,
        const ZtActionCall(
          id: 'a',
          action: 'tasks.add',
          values: {'title': 'x'},
          protocol: ZtActionContract.protocol + 1,
        ),
      );
      expect(newer.status, ZtActionStatus.needsUpdate);
      expect(edited, isEmpty);
    });

    testWidgets('mark done: asks first, with the task named', (tester) async {
      final milk = Task.create(title: 'Buy milk');
      final result = await run(
        tester,
        const ZtActionCall(
          id: 'a',
          action: 'tasks.complete',
          values: {'title': 'buy milk'},
        ),
        tasks: [milk],
        during: () async {
          expect(find.text('Mark as done?'), findsOneWidget);
          expect(find.text('Buy milk'), findsOneWidget);
          // Nothing happened yet.
          expect(completed, isEmpty);
          // The two buttons stay inside the screen and clear of each
          // other (on a narrow phone the suite's theme stacks them).
          final cancel = tester.getRect(find.byKey(const Key('action-cancel')));
          final mark = tester.getRect(
            find.byKey(const Key('action-mark-done')),
          );
          expect(cancel.overlaps(mark), false);
          for (final button in [cancel, mark]) {
            expect(button.left, greaterThan(0));
            expect(button.right, lessThan(360));
            expect(button.bottom, lessThan(740));
          }
          await tester.tap(find.byKey(const Key('action-mark-done')));
          await tester.pumpAndSettle();
        },
      );
      expect(result.status, ZtActionStatus.done);
      expect(result.itemId, milk.id);
      expect(completed, [milk.id]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('mark done: several fit, so the person picks; Cancel changes '
        'nothing', (tester) async {
      final a = Task.create(title: 'Buy milk');
      final b = Task.create(title: 'Buy milk and bread');
      const call = ZtActionCall(
        id: 'a',
        action: 'tasks.complete',
        values: {'title': 'milk'},
      );
      final picked = await run(
        tester,
        call,
        tasks: [a, b],
        locale: const Locale('he'),
        during: () async {
          expect(find.text('לסמן כבוצעה?'), findsOneWidget);
          // Nothing is picked for the person.
          expect(
            tester
                .widget<TextButton>(find.byKey(const Key('action-mark-done')))
                .onPressed,
            isNull,
          );
          await tester.tap(find.byKey(Key('action-task-${b.id}')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('action-mark-done')));
          await tester.pumpAndSettle();
        },
      );
      expect(picked.itemId, b.id);
      expect(completed, [b.id]);

      final cancelled = await run(
        tester,
        call,
        tasks: [a, b],
        during: () async {
          await tester.tap(find.byKey(const Key('action-cancel')));
          await tester.pumpAndSettle();
        },
      );
      expect(cancelled.status, ZtActionStatus.cancelled);
      expect(completed, isEmpty);
    });

    testWidgets('mark done: no such task says so', (tester) async {
      final result = await run(
        tester,
        const ZtActionCall(
          id: 'a',
          action: 'tasks.complete',
          values: {'title': 'rent'},
        ),
        tasks: [Task.create(title: 'Buy milk')],
      );
      expect(result.status, ZtActionStatus.rejected);
      expect(result.message, 'No open task named "rent" in ZT Tasks.');
      expect(completed, isEmpty);
    });
  });
}
