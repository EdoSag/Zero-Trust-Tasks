import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zero_trust_tasks/core/services/notification_service.dart';
import 'package:zero_trust_tasks/core/services/pending_actions_store.dart';
import 'package:zero_trust_tasks/models/pending_task_action.dart';
import 'package:zero_trust_tasks/models/task.dart';
import 'package:zt_reminders/zt_reminders.dart';

/// Task reminders through zt_reminders: the same channel, ids and payload
/// as before the move.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ZtMemoryNotifications phone;
  late NotificationService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    phone = ZtMemoryNotifications();
    service = NotificationService.forTesting(phone);
    await service.init();
  });

  DateTime later([int hours = 2]) => DateTime.now().add(Duration(hours: hours));

  test('a reminder keeps its channel, id, buttons and payload', () {
    final task = Task.create(title: 'Pay rent', reminderAt: later());
    final reminder = service.reminderFor(task)!;
    expect(reminder.id, task.id.hashCode);
    expect(reminder.channel.id, 'task_reminders');
    expect(reminder.channel.importance, Importance.high);
    expect(reminder.channel.priority, Priority.high);
    expect([for (final a in reminder.actions) a.id], ['complete', 'snooze']);
    expect(reminder.exact, isTrue);
    final payload = jsonDecode(reminder.payload!) as Map<String, dynamic>;
    expect(payload.keys, unorderedEquals(['id', 't', 'b']));
    expect(payload['id'], task.id);
    // Task details off: the title stays out of the notification.
    expect(reminder.title, isNot(contains('Pay rent')));
    expect(phone.channels.keys, contains('task_reminders'));
  });

  test('with task details on, the title shows', () {
    service.showTaskDetailsInNotifications = true;
    final task = Task.create(title: 'Pay rent', reminderAt: later());
    expect(service.reminderFor(task)!.title, 'Pay rent');
  });

  test('a sync sets open tasks and cancels done ones', () async {
    final open = Task.create(title: 'Open', reminderAt: later());
    final done = Task.create(
      title: 'Done',
      reminderAt: later(),
    ).copyWith(isCompleted: true);
    final past = Task.create(
      title: 'Past',
      reminderAt: DateTime.now().subtract(const Duration(hours: 1)),
    );
    final none = Task.create(title: 'None');
    await service.syncTasks([open, done, past, none], sharedReady: true);
    expect(phone.scheduled.keys, [open.id.hashCode]);

    await service.syncTasks([
      open.copyWith(isCompleted: true),
    ], sharedReady: true);
    expect(phone.scheduled, isEmpty);
  });

  test('a removed reminder is cancelled', () async {
    final task = Task.create(title: 'Call', reminderAt: later());
    await service.syncTasks([task], sharedReady: true);
    expect(phone.scheduled.keys, [task.id.hashCode]);
    await service.syncTasks([
      task.copyWith(clearReminderAt: true),
    ], sharedReady: true);
    expect(phone.scheduled, isEmpty);
  });

  test("until shared lists are read, others' reminders stay", () async {
    final shared = Task.create(title: 'Shared', reminderAt: later());
    await service.syncTasks([shared], sharedReady: true);
    final mine = Task.create(title: 'Mine', reminderAt: later());

    await service.syncTasks([mine], sharedReady: false);
    expect(
      phone.scheduled.keys,
      unorderedEquals([shared.id.hashCode, mine.id.hashCode]),
    );

    await service.syncTasks([mine], sharedReady: true);
    expect(phone.scheduled.keys, [mine.id.hashCode]);
  });

  test(
    'Snooze queues the action and sets the reminder again in an hour',
    () async {
      final task = Task.create(title: 'Water plants', reminderAt: later());
      await service.syncTasks([task], sharedReady: true);
      final set = phone.scheduled[task.id.hashCode]!;

      var queued = 0;
      final sub = service.actionQueued.listen((_) => queued++);
      phone.tap(
        ZtReminderTap(
          id: set.id,
          payload: ztReminderPayload(set.payload),
          action: 'snooze',
        ),
      );
      await pumpEventQueue();
      await sub.cancel();

      expect(queued, 1);
      final actions = await const PendingActionsStore().pending();
      expect(actions.single.type, PendingTaskActionType.snooze);
      expect(actions.single.taskId, task.id);
      final snoozed = phone.scheduled[task.id.hashCode]!;
      expect(
        snoozed.when!.isAfter(DateTime.now().add(const Duration(minutes: 59))),
        isTrue,
      );
      expect(
        TaskReminderPayload.tryParse(ztReminderPayload(snoozed.payload))!
            .snoozed,
        isTrue,
      );

      // The task hasn't moved yet (locked): the snoozed reminder stays.
      final passed = task.copyWith(
        reminderAt: DateTime.now().subtract(const Duration(minutes: 1)),
      );
      await service.syncTasks([passed], sharedReady: true);
      expect(phone.scheduled.keys, [task.id.hashCode]);

      // Completed on another phone meanwhile: it goes.
      await service.syncTasks([
        passed.copyWith(isCompleted: true),
      ], sharedReady: true);
      expect(phone.scheduled, isEmpty);
    },
  );

  test('Complete queues the action', () async {
    final task = Task.create(title: 'Water plants', reminderAt: later());
    await service.syncTasks([task], sharedReady: true);
    final set = phone.scheduled[task.id.hashCode]!;
    phone.tap(
      ZtReminderTap(
        id: set.id,
        payload: ztReminderPayload(set.payload),
        action: 'complete',
      ),
    );
    await pumpEventQueue();
    final actions = await const PendingActionsStore().pending();
    expect(actions.single.type, PendingTaskActionType.complete);
    expect(phone.scheduled, isEmpty);
  });

  test('a payload set before the move still reads', () {
    final old = jsonEncode({
      'id': 'task-1',
      't': 'Task reminder',
      'b': 'You have a task reminder',
    });
    final read = TaskReminderPayload.tryParse(ztReminderPayload(old))!;
    expect(read.taskId, 'task-1');
    expect(read.notificationId, 'task-1'.hashCode);
    expect(read.snoozed, isFalse);
  });

  test('an assignment shows at once on the shared lists channel', () async {
    final task = Task.create(title: 'Bring chairs');
    await service.showAssigned(task, 'Dana');
    expect(phone.shown.single.id, 'assigned:${task.id}'.hashCode);
    expect(phone.shown.single.channel.id, 'shared_lists');
  });
}
