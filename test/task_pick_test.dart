import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_trust_core/zero_trust_core.dart' show ZtLanguages;
import 'package:zero_trust_tasks/globals/providers.dart';
import 'package:zero_trust_tasks/globals/task_manager.dart';
import 'package:zero_trust_tasks/l10n/generated/app_l10n_en.dart';
import 'package:zero_trust_tasks/l10n/l10n.dart';
import 'package:zero_trust_tasks/models/sub_task.dart';
import 'package:zero_trust_tasks/models/task.dart';
import 'package:zero_trust_tasks/pages/task_pick.dart';
import 'package:zt_keyboard_pick/testing.dart';
import 'package:zt_keyboard_pick/zt_keyboard_pick.dart';

class MemoryWriter implements TaskWriter {
  @override
  Future<void> save(Task task) async {}
  @override
  Future<void> delete(String taskId) async {}
}

void main() {
  final dentist = Task.create(
    title: 'Call the dentist',
    dueDate: DateTime(2026, 11, 24, 10, 30),
    links: ['https://dentist.example'],
  );
  final shopping = Task.create(
    title: 'Shopping',
    dueDate: DateTime(2026, 11, 23),
    subTasks: [SubTask(id: 'a', title: 'Milk'), SubTask(id: 'b', title: 'Bread', isCompleted: true)],
  );
  final someday = Task.create(title: 'Read a book', description: 'Something by Amos Oz');
  final done = Task.create(title: 'Pay the dentist bill').copyWith(isCompleted: true);
  final archived = Task.create(title: 'Old dentist note').copyWith(isArchived: true);
  final trashed = Task.create(title: 'Trashed dentist').copyWith(deletedAt: DateTime(2026, 11, 1));
  final all = [someday, dentist, done, archived, trashed, shopping];

  test('offers open tasks, soonest due first, undated last', () {
    expect(pickTasks(all, '').map((t) => t.title), ['Shopping', 'Call the dentist', 'Read a book']);
  });

  test('a search finds done tasks too, open first, never archived or trashed', () {
    expect(pickTasks(all, 'DENTIST').map((t) => t.title), ['Call the dentist', 'Pay the dentist bill']);
    expect(pickTasks(all, 'amos').single.title, 'Read a book');
    expect(pickTasks(all, 'milk').single.title, 'Shopping');
    expect(pickTasks(all, 'zzz'), isEmpty);
  });

  test('a task offers its title, due date, checklist and links', () {
    final l = AppL10nEn();
    expect(pickValues(dentist, l).map((v) => v.$3), [
      'Call the dentist',
      'Tuesday, November 24, 2026, 10:30',
      'Call the dentist, Tuesday, November 24, 2026, 10:30',
      'https://dentist.example',
    ]);
    expect(pickValues(shopping, l).map((v) => v.$3), [
      'Shopping',
      'Monday, November 23, 2026',
      'Shopping, Monday, November 23, 2026',
      'Shopping\n☐ Milk\n☑ Bread',
    ]);
  });

  /// Tasks as TasksHooks opens the pick once unlocked:
  /// `takeTasksKeyboardPick` over [picks], in place of the real way to the
  /// asking app.
  Future<bool? Function()> take(WidgetTester tester, FakeZtKeyboardPick picks, TaskManager manager) async {
    bool? taken;
    final previous = ZtKeyboardPick.instance;
    ZtKeyboardPick.instance = picks;
    addTearDown(() => ZtKeyboardPick.instance = previous);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          taskManagerProvider.overrideWith((ref) => manager),
          remindersEnabledProvider.overrideWithValue(false),
        ],
        child: MaterialApp(
          supportedLocales: const [Locale('en'), Locale('he')],
          localizationsDelegates: const [AppL10n.delegate, ...ZtLanguages.delegates],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => taken = await takeTasksKeyboardPick(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return () => taken;
  }

  Future<TaskManager> managerWith(List<Task> tasks) async {
    final manager = TaskManager(reminders: false)..attach(writer: MemoryWriter());
    for (final t in tasks) {
      await manager.addTask(t);
    }
    return manager;
  }

  testWidgets('tapping a task, then a value, hands only that text back', (tester) async {
    final manager = await managerWith([someday, dentist, shopping]);
    final picks = FakeZtKeyboardPick(pending: const ZtPickRequest());
    final taken = await take(tester, picks, manager);
    expect(find.text('Insert into ZT Keyboard'), findsOneWidget);
    // Soonest first, on screen in that order.
    final shoppingY = tester.getTopLeft(find.text('Shopping')).dy;
    final dentistY = tester.getTopLeft(find.text('Call the dentist')).dy;
    final bookY = tester.getTopLeft(find.text('Read a book')).dy;
    expect(shoppingY, lessThan(dentistY));
    expect(dentistY, lessThan(bookY));

    await tester.tap(find.text('Call the dentist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('https://dentist.example'));
    await tester.pumpAndSettle();
    expect(taken(), isTrue);
    expect(picks.answers.single?.text, 'https://dentist.example');
    // The task goes along; the Android side passes it on only when the
    // asker wanted the item (WANT_ITEM).
    expect(picks.answers.single?.item?.id, dentist.id);

    // Asked again: a search, then a task with a title and a description: a
    // sheet asks which.
    picks.pending = const ZtPickRequest();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'book');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read a book'));
    await tester.pumpAndSettle();
    expect(find.text('Description'), findsOneWidget);
    await tester.tap(find.text('Something by Amos Oz'));
    await tester.pumpAndSettle();
    expect(picks.answers.last?.text, 'Something by Amos Oz');
    expect(picks.answers, hasLength(2));
  });

  testWidgets('a task with one thing to type answers it at once', (tester) async {
    final only = Task.create(title: 'Water the plants');
    final picks = FakeZtKeyboardPick(pending: const ZtPickRequest());
    await take(tester, picks, await managerWith([only]));
    await tester.tap(find.text('Water the plants'));
    await tester.pumpAndSettle();
    expect(picks.answers.single?.text, 'Water the plants');
  });

  testWidgets('going back answers nothing', (tester) async {
    final picks = FakeZtKeyboardPick(pending: const ZtPickRequest());
    final taken = await take(tester, picks, await managerWith([dentist]));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(taken(), isTrue);
    expect(picks.answers, [null]);
  });

  testWidgets('no pick page without a request', (tester) async {
    final picks = FakeZtKeyboardPick();
    final taken = await take(tester, picks, await managerWith([dentist]));
    expect(find.text('Insert into ZT Keyboard'), findsNothing);
    expect(taken(), isFalse);
    expect(picks.answers, isEmpty);
  });

  testWidgets('nothing to offer says so, open tasks or a search', (tester) async {
    final picks = FakeZtKeyboardPick(pending: const ZtPickRequest());
    await take(tester, picks, await managerWith([done]));
    expect(find.text('No open tasks. Search to find done ones.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No tasks found'), findsOneWidget);
  });
}
