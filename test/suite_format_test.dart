import 'package:flutter_test/flutter_test.dart';
import 'package:zero_trust_tasks/data/task_collections.dart';
import 'package:zero_trust_tasks/models/recurrence_rule.dart';
import 'package:zero_trust_tasks/models/sub_task.dart';
import 'package:zero_trust_tasks/models/task.dart';
import 'package:zero_trust_tasks/models/task_list.dart';
import 'package:zero_trust_tasks/task_priority.dart';
import 'package:zt_suite_items/zt_suite_items.dart'
    show SuiteTask, SuiteTaskList;

/// The other apps read ZT Tasks' items through the core's shared reader
/// (zt_suite_items). These pin Tasks' own item format to it, so a change
/// on either side shows up here.
void main() {
  test("a task as Tasks stores it reads through the shared reader", () {
    final due = DateTime(2026, 12, 20, 14, 30);
    final task = Task.create(
      title: 'Call the plumber',
      description: 'About the sink',
      notes: 'Ask for Sunday',
      priority: TaskPriority.high,
      dueDate: due,
      tags: ['home'],
      subTasks: [SubTask(id: 's1', title: 'Find the number')],
      listId: 'list-1',
      noteIds: ['n1'],
      contactIds: ['c1'],
      recurrence: const RecurrenceRule(frequency: RecurrenceFrequency.weekly),
    );
    final json = tasksCollection.encode(task);
    expect(
      json.containsKey('kind'),
      isFalse,
      reason: 'tasks are the items without a kind',
    );
    expect(json['_v'], 1);

    final read = SuiteTask.fromItem(task.id, json)!;
    expect(read.title, 'Call the plumber');
    expect(read.description, 'About the sink');
    expect(read.notes, 'Ask for Sunday');
    expect(read.priority, 'high');
    expect(read.due, due);
    expect(read.hasTime, isTrue);
    expect(read.listId, 'list-1');
    expect(read.tags, ['home']);
    expect(read.subTasks, ['Find the number']);
    expect(read.noteIds, ['n1']);
    expect(read.contactIds, ['c1']);
    expect(read.repeats, isTrue);
    expect(read.completed, isFalse);
    expect(read.isLive, isTrue);
    expect(SuiteTaskList.fromItem(task.id, json), isNull);
  });

  test('done, archived and deleted tasks read as such; the default list is "default"', () {
    final now = DateTime(2026, 12, 16, 9);
    final task = Task.create(title: 'Old').copyWith(
      isCompleted: true,
      completedAt: now,
      isArchived: true,
      deletedAt: now,
    );
    final read = SuiteTask.fromItem(task.id, tasksCollection.encode(task))!;
    expect(read.completed, isTrue);
    expect(read.completedAt, now);
    expect(read.archived, isTrue);
    expect(read.deleted, isTrue);
    expect(read.isLive, isFalse);
    expect(read.listId, SuiteTaskList.defaultId);
    expect(TaskList.defaultId, SuiteTaskList.defaultId);
  });

  test('a list as Tasks stores it reads through the shared reader', () {
    final list = TaskList.create(name: 'Work');
    final json = taskListsCollection.encode(list);
    expect(json['kind'], 'task_list');
    final read = SuiteTaskList.fromItem(list.id, json)!;
    expect(read.name, 'Work');
    expect(SuiteTask.fromItem(list.id, json), isNull);
  });

  test('a task another app makes with the shared reader opens in Tasks', () {
    final now = DateTime(2026, 12, 16, 9);
    final json = SuiteTask.newJson(
      title: 'From Notes',
      due: DateTime(2026, 12, 18, 10),
      hasTime: true,
      notes: 'see note',
      now: now,
    );
    final task = Task.fromJson(<String, dynamic>{...json, 'id': 'from-notes'});
    expect(task.title, 'From Notes');
    expect(task.dueDate, DateTime(2026, 12, 18, 10));
    expect(task.notes, 'see note');
    expect(task.priority, TaskPriority.medium);
    expect(task.isCompleted, isFalse);
    expect(json['_v'], tasksCollection.version);

    final ticked = SuiteTask.completedJson(json, true, now);
    expect(
      Task.fromJson(<String, dynamic>{...ticked, 'id': 'from-notes'})
          .isCompleted,
      isTrue,
    );
  });
}
