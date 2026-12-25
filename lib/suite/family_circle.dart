import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zero_trust_tasks/models/task.dart';
import 'package:zero_trust_tasks/models/task_list.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

/// S-10 and L-2: a list in the ZT Family circle's family hub (shopping,
/// chores). Only for lists whose owner chose a circle
/// ([TaskList.familyCircle]); everyone in that circle then sees the list's
/// name and tasks, so it is off until asked for.
///
/// The circle gets a read-only copy, under the writing account's user id
/// (every account has a list called `default`, and list ids are only
/// unique per account): `tasks/list/<user>/<list id>` (kind `tasks.list`)
/// and one `tasks/item/<user>/<task id>` (kind `tasks.item`) per open task,
/// and per task done in the last week, each with the common
/// [ZtFamilySummary] (`due`, `done`, `list` = the list's item id). The
/// tasks stay in the list; this account's phones refresh the copy, and
/// deleted, moved and old done tasks, switched-off lists and deleted lists
/// are removed. Other members' copies are never touched.
///
/// The circles are read and written through Core's shared family-circle
/// reader and publisher (`ztFamilyCirclesProvider`,
/// `ztFamilyPublisherProvider` in zt_sharing_ui): nothing while the vault is
/// locked, one run at a time, and the circles read again after a write. The
/// items, their ids and their JSON are the same as before, so ZT Family and
/// Tasks on a phone that still runs the old code read them the same way.
abstract final class FamilyCircleLists {
  static const app = 'tasks';
  static const listKind = 'tasks.list';
  static const itemKind = 'tasks.item';

  /// Done tasks stay in the hub this long.
  static const keepDone = Duration(days: 7);

  static String listItemId(String user, String listId) =>
      ZtFamilySpace.itemId(app, 'list', '$user/$listId');
  static String taskItemId(String user, String taskId) =>
      ZtFamilySpace.itemId(app, 'item', '$user/$taskId');

  /// Whether a circle item is one [user] wrote: theirs to update or remove.
  static bool isMine(String itemId, String user) =>
      itemId.startsWith('$app/list/$user/') ||
      itemId.startsWith('$app/item/$user/');

  /// What circle [circleId] should hold of [user]'s [lists]: those shown
  /// there and their tasks. [inList] says whether a task is in a list
  /// (tasks with an unknown list belong to the default one).
  static Map<String, Map<String, Object?>> itemsFor(
    String circleId,
    String user,
    List<TaskList> lists,
    Iterable<Task> tasks,
    bool Function(TaskList list, Task task) inList,
    DateTime now,
  ) {
    final out = <String, Map<String, Object?>>{};
    for (final list in lists) {
      if (list.isShared || list.familyCircle != circleId) continue;
      final listId = listItemId(user, list.id);
      out[listId] = ZtFamilySummary(title: list.name, kind: listKind)
          .addTo({'kind': listKind, 'name': list.name});
      for (final t in tasks) {
        if (t.deletedAt != null || t.isArchived || !inList(list, t)) continue;
        if (t.isCompleted &&
            (t.completedAt == null ||
                now.difference(t.completedAt!) > keepDone)) {
          continue;
        }
        out[taskItemId(user, t.id)] = ZtFamilySummary(
          title: t.title.trim(),
          kind: itemKind,
          due: t.dueDate,
          done: t.isCompleted,
          list: listId,
        ).addTo({'kind': itemKind, 'title': t.title.trim()});
      }
    }
    return out;
  }

  /// What to save and delete in one circle: [want] compared with what it
  /// holds (the shared `ztFamilyDiff`). [user]'s items that aren't wanted
  /// any more go (whether the list was switched off or deleted); everyone
  /// else's stay ([isMine]).
  static ZtFamilyChanges diff({
    required Iterable<LocalItem> existing,
    required Map<String, Map<String, Object?>> want,
    required String user,
  }) => ztFamilyDiff(
    existing: existing,
    want: want,
    app: app,
    mayDelete: (i) => isMine(i.itemId, user),
  );

  /// What Tasks keeps in every circle this phone is in, for the shared
  /// publisher (`ztFamilyPublisherProvider`): in each circle, the account's
  /// [lists] shown there and their tasks ([itemsFor], under the circle's
  /// own user id), and only this account's items removed ([isMine]).
  static ZtFamilyPublication publication({
    required List<TaskList> lists,
    required Iterable<Task> tasks,
    required bool Function(TaskList list, Task task) inList,
    required DateTime now,
  }) => ZtFamilyPublication(
    app: app,
    want: (circle) => itemsFor(circle.spaceId, circle.myUserId, lists, tasks, inList, now),
    mayDelete: (item, circle) => isMine(item.itemId, circle.myUserId),
  );
}
