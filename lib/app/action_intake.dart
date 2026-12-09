import 'package:flutter/material.dart';
import 'package:zero_trust_tasks/l10n/l10n.dart';
import 'package:zero_trust_tasks/models/task.dart';
import 'package:zero_trust_tasks/models/task_list.dart';
import 'package:zt_actions/zt_actions.dart';

/// The actions ZT Assist can hand to ZT Tasks. The same ids are named in
/// AndroidManifest.xml (`bz.zerotrust.actions`).
const taskActions = {'tasks.add', 'tasks.complete'};

/// The task "add a task" asks for, not saved yet: the editor opens filled
/// in with it and the person taps Save. A time without a day means today,
/// or tomorrow when that time has passed. A list is used only when one of
/// the person's own lists has that name.
Task actionTaskDraft(
  Map<String, Object> values, {
  List<TaskList> lists = const [],
  DateTime? now,
}) {
  final clock = now ?? DateTime.now();
  final date = _day(values['date']);
  final time = _minutes(values['time']);
  DateTime? due;
  if (date != null) {
    due = time == null
        ? date
        : DateTime(date.year, date.month, date.day, time ~/ 60, time % 60);
  } else if (time != null) {
    due = DateTime(clock.year, clock.month, clock.day, time ~/ 60, time % 60);
    if (!due.isAfter(clock)) due = due.add(const Duration(days: 1));
  }
  final wanted = (values['list'] as String? ?? '').trim().toLowerCase();
  final list = wanted.isEmpty
      ? null
      : lists.where((l) => l.name.trim().toLowerCase() == wanted).firstOrNull;
  return Task.create(
    title: (values['title'] as String? ?? '').trim(),
    dueDate: due,
    listId: list == null || list.id == TaskList.defaultId ? null : list.id,
  );
}

DateTime? _day(Object? value) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch('${value ?? ''}');
  if (m == null) return null;
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

int? _minutes(Object? value) {
  final m = RegExp(r'^(\d{2}):(\d{2})$').firstMatch('${value ?? ''}');
  if (m == null) return null;
  return int.parse(m[1]!) * 60 + int.parse(m[2]!);
}

/// The open tasks "mark X done" can mean: the ones named exactly [title]
/// (whatever the capitals), or, when there is none, the ones whose title
/// holds it. Done, archived and deleted tasks are never offered.
List<Task> tasksNamed(String title, Iterable<Task> tasks) {
  final wanted = title.trim().toLowerCase();
  if (wanted.isEmpty) return const [];
  final open = [
    for (final task in tasks)
      if (!task.isCompleted && !task.isArchived && task.deletedAt == null) task,
  ];
  final exact = [
    for (final task in open)
      if (task.title.trim().toLowerCase() == wanted) task,
  ];
  if (exact.isNotEmpty) return exact;
  return [
    for (final task in open)
      if (task.title.toLowerCase().contains(wanted)) task,
  ];
}

/// Carries out [call] from ZT Assist and gives the answer to send back.
/// Nothing is saved without the person's tap: adding opens the editor
/// filled in ([openEditor] says whether it was saved), and marking done
/// asks first, with the task named.
Future<ZtActionResult> runTaskAction(
  BuildContext context,
  ZtActionCall call, {
  required List<Task> tasks,
  required List<TaskList> lists,
  required Future<bool> Function(Task draft) openEditor,
  required Future<void> Function(String taskId) complete,
}) async {
  final l = context.l10n;
  final spec = ZtActionCatalog.byId(call.action);
  if (spec == null ||
      !taskActions.contains(call.action) ||
      call.protocol > ZtActionContract.protocol) {
    return const ZtActionResult(ZtActionStatus.needsUpdate);
  }
  // Checked again here: what arrives is never trusted as it is.
  final values = spec.check(call.values).values;
  final title = (values['title'] as String? ?? '').trim();
  if (title.isEmpty) {
    return ZtActionResult(ZtActionStatus.rejected, message: l.actionNoTitle);
  }
  if (call.action == 'tasks.add') {
    final saved = await openEditor(actionTaskDraft(values, lists: lists));
    return ZtActionResult(
      saved ? ZtActionStatus.done : ZtActionStatus.cancelled,
    );
  }
  final matches = tasksNamed(title, tasks);
  if (matches.isEmpty) {
    return ZtActionResult(
      ZtActionStatus.rejected,
      message: l.actionNoSuchTask(title),
    );
  }
  if (!context.mounted) return const ZtActionResult(ZtActionStatus.cancelled);
  final picked = await showDialog<Task>(
    context: context,
    builder: (_) => _CompleteDialog(matches: matches.take(6).toList()),
  );
  if (picked == null) return const ZtActionResult(ZtActionStatus.cancelled);
  await complete(picked.id);
  return ZtActionResult(ZtActionStatus.done, itemId: picked.id);
}

/// "Mark as done?" with the task named; with several that fit, the person
/// picks which one.
class _CompleteDialog extends StatefulWidget {
  const _CompleteDialog({required this.matches});

  final List<Task> matches;

  @override
  State<_CompleteDialog> createState() => _CompleteDialogState();
}

class _CompleteDialogState extends State<_CompleteDialog> {
  late Task? _picked = widget.matches.length == 1
      ? widget.matches.single
      : null;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(l.actionMarkDoneTitle),
      contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final task in widget.matches)
              ListTile(
                key: Key('action-task-${task.id}'),
                leading: Icon(
                  task.id == _picked?.id
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                  color: task.id == _picked?.id ? scheme.primary : null,
                ),
                title: Text(task.title),
                onTap: () => setState(() => _picked = task),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('action-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        TextButton(
          key: const Key('action-mark-done'),
          onPressed: _picked == null
              ? null
              : () => Navigator.of(context).pop(_picked),
          child: Text(l.actionMarkDone),
        ),
      ],
    );
  }
}
