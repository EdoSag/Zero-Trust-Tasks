import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:zero_trust_tasks/globals/providers.dart';
import 'package:zero_trust_tasks/l10n/l10n.dart';
import 'package:zero_trust_tasks/models/task.dart';
import 'package:zt_keyboard_pick/zt_keyboard_pick.dart';

/// What is offered to ZT Keyboard: without a [query], every open task
/// (not done, archived or in the trash), the soonest due first and tasks
/// without a date after them. With a [query], every task that isn't
/// archived or in the trash whose title, description, notes, tags or
/// checklist hold it, open ones first.
List<Task> pickTasks(List<Task> tasks, String query) {
  final q = query.trim().toLowerCase();
  bool matches(Task t) =>
      t.title.toLowerCase().contains(q) ||
      (t.description ?? '').toLowerCase().contains(q) ||
      (t.notes ?? '').toLowerCase().contains(q) ||
      t.tags.any((tag) => tag.toLowerCase().contains(q)) ||
      t.subTasks.any((s) => s.title.toLowerCase().contains(q));
  final out = [
    for (final t in tasks)
      if (t.deletedAt == null && !t.isArchived && (q.isEmpty ? !t.isCompleted : matches(t))) t,
  ];
  out.sort((a, b) {
    if (a.isCompleted != b.isCompleted) return a.isCompleted ? 1 : -1;
    final ad = a.dueDate;
    final bd = b.dueDate;
    if (ad != null && bd != null && ad != bd) return ad.compareTo(bd);
    if ((ad == null) != (bd == null)) return ad == null ? 1 : -1;
    return a.title.toLowerCase().compareTo(b.title.toLowerCase());
  });
  return out;
}

/// "Tuesday, November 24, 2026", with the time when one is set.
String pickDue(DateTime due) {
  final day = DateFormat.yMMMMEEEEd().format(due);
  if (due.hour == 0 && due.minute == 0) return day;
  return '$day, ${DateFormat.Hm().format(due)}';
}

/// The texts one task can hand to the keyboard: (icon, what it is, text).
/// The checklist is the task's title and each step on its own line, as a
/// list a message can show.
List<(IconData, String, String)> pickValues(Task task, AppL10n l10n) {
  final title = task.title.trim();
  final description = (task.description ?? '').trim();
  final notes = (task.notes ?? '').trim();
  final steps = [
    for (final s in task.subTasks)
      if (s.title.trim().isNotEmpty) '${s.isCompleted ? '☑' : '☐'} ${s.title.trim()}',
  ];
  return [
    if (title.isNotEmpty) (Icons.title, l10n.insertTaskTitle, title),
    if (task.dueDate != null) (Icons.event, l10n.insertTaskDue, pickDue(task.dueDate!)),
    if (task.dueDate != null && title.isNotEmpty)
      (Icons.event_note, l10n.insertTaskTitleAndDue, '$title, ${pickDue(task.dueDate!)}'),
    if (steps.isNotEmpty)
      (Icons.checklist, l10n.insertTaskChecklist, [if (title.isNotEmpty) title, ...steps].join('\n')),
    if (description.isNotEmpty) (Icons.notes, l10n.description, description),
    if (notes.isNotEmpty) (Icons.sticky_note_2_outlined, l10n.notes, notes),
    for (final link in task.links)
      if (link.trim().isNotEmpty) (Icons.link, l10n.insertTaskLink, link.trim()),
  ];
}

/// ZT Keyboard's "Insert from ZT apps" key, or ZT Time asking for a task,
/// opened Tasks. Called once the vault is unlocked: when this screen was
/// opened for a pick (the Android side, `ZtKeyboardPick.onCreate` in
/// MainActivity, already checked that the asking app is signed with this
/// app's own key), opens [TasksPickPage] and hands back the one text the
/// user tapped (with the task, when ZT Time asked for it), or nothing when
/// they go back. Returns whether there was a pick.
Future<bool> takeTasksKeyboardPick(BuildContext context) =>
    ztTakeKeyboardPick(context, (request) => TasksPickPage(wantItem: request.wantsItem));

/// The task a picked text came from, for an asker that wants it (ZT Time
/// links its entry back to it): its id and title.
ZtPickItem pickItemOf(Task task) => ZtPickItem(id: task.id, title: task.title);

/// The rows of the pick page for [tasks] and the text in the search field
/// ([pickTasks]): a row per task (its title, or "Untitled task", and when
/// it is due), and a tap opens a sheet of what to type of it
/// ([pickValues]), or types the only one at once.
List<ZtPickSection> taskPickSections(List<Task> tasks, String query, AppL10n l10n) => [
  ZtPickSection(
    entries: [
      for (final t in pickTasks(tasks, query))
        ZtPickEntry(
          key: ValueKey('pick-task-${t.id}'),
          leading: Icon(t.isCompleted ? Icons.check_circle_outline : Icons.radio_button_unchecked),
          title: t.title.trim().isEmpty ? l10n.insertUntitledTask : t.title,
          subtitle: t.dueDate == null ? null : pickDue(t.dueDate!),
          item: pickItemOf(t),
          choices: [
            for (final (icon, label, text) in pickValues(t, l10n)) ZtPickEntry.value(text, label: label, icon: icon),
          ],
        ),
    ],
  ),
];

/// Opened by ZT Keyboard's "Insert from ZT apps" key, once the vault is
/// unlocked: the user taps a task and then what to type of it. The shared
/// pick page (`ZtPickPage`) with Tasks' own tasks and words; pops with
/// that text (and the task), or with nothing when the user goes back. Only
/// the tapped text leaves the app.
///
/// With [wantItem] (ZT Time asks for a task to link a time entry to), a
/// tap on a task answers at once with its title.
class TasksPickPage extends ConsumerWidget {
  const TasksPickPage({super.key, this.wantItem = false});

  final bool wantItem;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tasks = ref.watch(taskManagerProvider).tasks;
    return ZtPickPage(
      title: l10n.insertIntoKeyboard,
      searchHint: l10n.insertSearchTasks,
      hint: l10n.insertPickTaskHint,
      wantsItem: wantItem,
      emptyText: (query) => query.trim().isEmpty ? l10n.insertNoOpenTasks : l10n.insertNoTasksFound,
      sections: (query) => taskPickSections(tasks, query, l10n),
    );
  }
}
