import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:zero_trust_tasks/core/services/pending_actions_store.dart';
import 'package:zero_trust_tasks/models/pending_task_action.dart';
import 'package:zero_trust_tasks/models/task.dart';
import 'package:zero_trust_tasks/l10n/l10n.dart';
import 'package:zt_reminders/zt_reminders.dart';

const _completeAction = 'complete';
const _snoozeAction = 'snooze';
const _iosCategory = 'task_reminder';

/// The reminders' channel id. Never change it: a new id is a new channel,
/// and the person's settings for the old one are lost.
const taskRemindersChannelId = 'task_reminders';

/// How long Snooze on a reminder waits.
const snoozeDuration = Duration(hours: 1);

ZtReminderChannel get _taskChannel => ZtReminderChannel(
  id: taskRemindersChannelId,
  name: currentL10n.taskReminders,
  description: currentL10n.remindersForYourTasks,
  importance: Importance.high,
  priority: Priority.high,
);

ZtReminderChannel get _sharedChannel => ZtReminderChannel(
  id: 'shared_lists',
  name: currentL10n.sharedListsChannel,
  description: currentL10n.sharedListsChannelDescription,
);

List<ZtReminderAction> get _buttons => [
  ZtReminderAction(_completeAction, currentL10n.complete),
  ZtReminderAction(_snoozeAction, currentL10n.snooze1Hour),
];

/// A reminder's notification id: the task id's hash, as before the move.
int taskReminderId(String taskId) => taskId.hashCode;

/// Complete or Snooze tapped while the app isn't running. Runs in its own
/// isolate without the vault: it only notes the task id (applied at the
/// next unlock) and, for Snooze, shows the same reminder again later.
@pragma('vm:entry-point')
void notificationActionInBackground(NotificationResponse response) {
  DartPluginRegistrant.ensureInitialized();
  unawaited(
    _handleAction(
      response.actionId,
      ztReminderPayload(response.payload),
      TasksNotificationsPlatform(),
    ),
  );
}

Future<bool> _handleAction(
  String? actionId,
  String? payload,
  ZtNotificationsPlatform platform,
) async {
  if (actionId != _completeAction && actionId != _snoozeAction) return false;
  final reminder = TaskReminderPayload.tryParse(payload);
  if (reminder == null) return false;
  final now = DateTime.now();
  if (actionId == _completeAction) {
    await const PendingActionsStore().add(
      PendingTaskAction(
        type: PendingTaskActionType.complete,
        taskId: reminder.taskId,
        at: now,
      ),
    );
    await platform.cancel(reminder.notificationId);
  } else {
    final until = now.add(snoozeDuration);
    await const PendingActionsStore().add(
      PendingTaskAction(
        type: PendingTaskActionType.snooze,
        taskId: reminder.taskId,
        until: until,
        at: now,
      ),
    );
    // Set here, not by a sync: the task itself only moves at the next
    // unlock. The payload says it is snoozed, so a sync keeps it till then.
    await platform.schedule(
      ZtScheduledReminder(
        id: reminder.notificationId,
        title: reminder.title,
        body: reminder.body,
        payload: TaskReminderPayload(
          reminder.taskId,
          reminder.title,
          reminder.body,
          snoozed: true,
        ).encode(),
        channel: _taskChannel,
        actions: _buttons,
        when: tz.TZDateTime.from(until.toUtc(), tz.UTC),
        exact: await platform.canScheduleExact(),
      ),
    );
  }
  return true;
}

/// What a reminder carries so its buttons work without the vault: the task
/// id and the text already on screen. The same JSON as before the move to
/// zt_reminders, plus `s` on a snoozed one.
@immutable
class TaskReminderPayload {
  const TaskReminderPayload(
    this.taskId,
    this.title,
    this.body, {
    this.snoozed = false,
  });

  final String taskId;
  final String title;
  final String body;

  /// Set again by Snooze, before the task itself has moved.
  final bool snoozed;

  int get notificationId => taskReminderId(taskId);

  /// Reads [raw] as the app set it (see [ztReminderPayload]).
  static TaskReminderPayload? tryParse(String? raw) {
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return TaskReminderPayload(
        json['id'] as String,
        json['t'] as String? ?? '',
        json['b'] as String? ?? '',
        snoozed: json['s'] == 1,
      );
    } on Object {
      return null;
    }
  }

  String encode() =>
      jsonEncode({'id': taskId, 't': title, 'b': body, if (snoozed) 's': 1});
}

/// The phone's notifications through [ZtLocalNotifications], with the one
/// thing Tasks needs beyond it: the iOS category that puts Complete and
/// Snooze on a reminder (Android takes its buttons with each reminder).
class TasksNotificationsPlatform implements ZtNotificationsPlatform {
  TasksNotificationsPlatform({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin() {
    _shared = ZtLocalNotifications(
      plugin: _plugin,
      onBackgroundResponse: notificationActionInBackground,
    );
  }

  final FlutterLocalNotificationsPlugin _plugin;
  late final ZtLocalNotifications _shared;
  void Function(ZtReminderTap tap)? _onTap;

  InitializationSettings get _settings => InitializationSettings(
    android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
    iOS: DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
      notificationCategories: [
        DarwinNotificationCategory(
          _iosCategory,
          actions: [
            DarwinNotificationAction.plain(_completeAction, currentL10n.complete),
            DarwinNotificationAction.plain(_snoozeAction, currentL10n.snooze1Hour),
          ],
        ),
      ],
    ),
  );

  Future<void> _start() async {
    await _plugin.initialize(
      settings: _settings,
      onDidReceiveNotificationResponse: (response) =>
          _onTap?.call(ZtReminderTap.fromResponse(response)),
      onDidReceiveBackgroundNotificationResponse:
          notificationActionInBackground,
    );
  }

  @override
  Future<ZtReminderTap?> initialize(
    void Function(ZtReminderTap tap) onTap,
  ) async {
    _onTap = onTap;
    await _start();
    final launch = await _plugin.getNotificationAppLaunchDetails();
    final response = launch?.notificationResponse;
    if ((launch?.didNotificationLaunchApp ?? false) && response != null) {
      return ZtReminderTap.fromResponse(response);
    }
    return null;
  }

  /// Registers the iOS buttons again in the app's language.
  Future<void> refreshLanguage() async {
    if (_onTap == null || defaultTargetPlatform != TargetPlatform.iOS) return;
    await _start();
  }

  @override
  Future<void> schedule(ZtScheduledReminder reminder) async {
    final when = reminder.when;
    if (reminder.channel.id != taskRemindersChannelId || when == null) {
      return _shared.schedule(reminder);
    }
    final details = ZtLocalNotifications.detailsFor(reminder);
    await _plugin.zonedSchedule(
      id: reminder.id,
      title: reminder.title,
      body: reminder.body,
      payload: reminder.payload,
      scheduledDate: when,
      notificationDetails: NotificationDetails(
        android: details.android,
        iOS: const DarwinNotificationDetails(categoryIdentifier: _iosCategory),
      ),
      androidScheduleMode: reminder.exact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: reminder.match,
    );
  }

  @override
  Future<void> createChannel(ZtReminderChannel channel) =>
      _shared.createChannel(channel);

  @override
  Future<bool> requestPermission() => _shared.requestPermission();

  @override
  Future<bool> canScheduleExact() => _shared.canScheduleExact();

  @override
  Future<void> requestExactAlarms() => _shared.requestExactAlarms();

  @override
  Future<List<ZtPendingReminder>> pending() => _shared.pending();

  @override
  Future<void> cancel(int id) => _shared.cancel(id);

  @override
  Future<void> cancelAll() => _shared.cancelAll();
}

/// Task reminders, with Complete and Snooze buttons, through zt_reminders.
class NotificationService {
  NotificationService._(this._platform) {
    _reminders = ZtReminders(platform: _platform, handleTap: _onTap);
  }

  /// [platform] in place of the phone's notifications.
  @visibleForTesting
  NotificationService.forTesting(ZtNotificationsPlatform platform)
    : this._(platform);

  static final NotificationService instance = NotificationService._(
    !kIsWeb &&
            (defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS)
        ? TasksNotificationsPlatform()
        : ZtMemoryNotifications(),
  );

  final ZtNotificationsPlatform _platform;
  late final ZtReminders _reminders;
  final _actions = StreamController<void>.broadcast();

  /// Fires when a reminder button was tapped while the app is open, so the
  /// queued action can be applied at once.
  Stream<void> get actionQueued => _actions.stream;

  /// Whether task title/description should appear in notifications.
  /// Default false = privacy-preserving generic text.
  bool showTaskDetailsInNotifications = false;

  /// Complete and Snooze while the app is open: queued like the ones
  /// pressed while it was closed, then applied at once.
  bool _onTap(ZtReminderTap tap) {
    final action = tap.action;
    if (action != _completeAction && action != _snoozeAction) return false;
    unawaited(
      _handleAction(action, tap.payload, _platform).then((handled) {
        if (handled) _actions.add(null);
      }, onError: (Object _) {}),
    );
    return true;
  }

  /// Sets up the time zone, the plugin and the reminders' channel. At
  /// launch, before the vault opens, so a tap that launched the app is kept.
  Future<void> init() async {
    await _reminders.initialize();
    await _reminders.createChannels([_taskChannel]);
  }

  /// The language changed in Settings: name the channel and register the
  /// iOS reminder buttons again in it.
  Future<void> refreshLanguage() async {
    await _reminders.createChannels([_taskChannel]);
    final platform = _platform;
    if (platform is TasksNotificationsPlatform) {
      await platform.refreshLanguage();
    }
  }

  /// Asks to show notifications, and for "Alarms & reminders": Google Play
  /// only allows USE_EXACT_ALARM for alarm clock and calendar apps, so
  /// Tasks asks for SCHEDULE_EXACT_ALARM, which Android 14+ leaves off
  /// until the user turns it on.
  Future<bool> requestPermissions() =>
      _reminders.requestPermission(exactAlarms: true);

  /// The reminder [task] wants on the phone, or null.
  @visibleForTesting
  ZtReminder? reminderFor(Task task) {
    final at = task.reminderAt;
    if (at == null || task.deletedAt != null || task.isCompleted) return null;
    final title = showTaskDetailsInNotifications
        ? task.title
        : currentL10n.taskReminder;
    final body = showTaskDetailsInNotifications
        ? (task.description ?? task.title)
        : currentL10n.youHaveATaskReminder;
    return ZtReminder.at(
      id: taskReminderId(task.id),
      at: at,
      title: title,
      body: body,
      payload: TaskReminderPayload(task.id, title, body).encode(),
      channel: _taskChannel,
      actions: _buttons,
      exact: true,
    );
  }

  /// Makes the phone's reminders match [tasks] (every task the app has
  /// read, shared lists' included). Until [sharedReady], reminders of
  /// tasks not in [tasks] are left alone: they may belong to a shared list
  /// not read yet. A snoozed reminder stays while its task is open, until
  /// the Snooze has moved the task itself.
  Future<void> syncTasks(List<Task> tasks, {required bool sharedReady}) {
    final now = DateTime.now();
    // Only reminders still to come: the sync sets none already past, and
    // a snoozed one stands in for a task reminder that has passed.
    final wanted = [
      for (final t in tasks)
        if (reminderFor(t) case final r? when r.at!.isAfter(now)) r,
    ];
    final wantedIds = {for (final r in wanted) r.id};
    final known = {for (final t in tasks) taskReminderId(t.id): t};
    return _reminders.sync(
      wanted,
      keep: (pending) {
        if (wantedIds.contains(pending.id)) return false;
        final task = known[pending.id];
        if (task == null) return !sharedReady;
        final open = task.deletedAt == null && !task.isCompleted;
        return open &&
            (TaskReminderPayload.tryParse(pending.payload)?.snoozed ?? false);
      },
    );
  }

  /// "Dana assigned you a task" for a task of a shared list. With task
  /// details off, the title stays out of the notification.
  Future<void> showAssigned(Task task, String byName) async {
    final title = currentL10n.assignedToYouTitle(byName);
    final body = showTaskDetailsInNotifications ? task.title : currentL10n.assignedToYouBody;
    await _reminders.show(
      id: 'assigned:${task.id}'.hashCode,
      title: title,
      body: body,
      channel: _sharedChannel,
      payload: TaskReminderPayload(task.id, title, body).encode(),
    );
  }
}
