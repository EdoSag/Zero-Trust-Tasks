import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_tasks/app/action_intake.dart';
import 'package:zero_trust_tasks/app/share_intake.dart';
import 'package:zero_trust_tasks/app/widget_launch.dart';
import 'package:zero_trust_tasks/core/services/home_widget_service.dart';
import 'package:zero_trust_tasks/core/services/notification_service.dart';
import 'package:zero_trust_tasks/core/services/pending_actions_store.dart';
import 'package:zero_trust_tasks/globals/providers.dart';
import 'package:zero_trust_tasks/components/quick_add_sheet.dart';
import 'package:zero_trust_tasks/pages/add_task_screen.dart';
import 'package:zero_trust_tasks/pages/pick_for_keyboard_page.dart';
import 'package:zero_trust_tasks/pages/task_details_screen.dart';
import 'package:zero_trust_tasks/l10n/l10n.dart';
import 'package:zero_trust_tasks/platform/keyboard_pick.dart';
import 'package:zero_trust_tasks/platform/links.dart';
import 'package:zero_trust_tasks/places/task_place_reminders.dart';
import 'package:zt_actions/zt_actions.dart';
import 'package:zt_places/zt_places.dart';
import 'package:zero_trust_tasks/sharing/shared_list_pages.dart';
import 'package:zero_trust_tasks/sharing/shared_lists.dart';
import 'package:zero_trust_tasks/sharing/task_comments.dart';
import 'package:zero_trust_tasks/suite/family_circle.dart';
import 'package:zero_trust_core/zero_trust_core.dart' show ztFamilySpacesProvider;

/// Whether [TasksHooks] talks to the platform (off in widget tests).
final platformHooksEnabledProvider = Provider<bool>((ref) => true);

/// Work that runs while the tasks are open: applies reminder and widget
/// taps made while the vault was locked, keeps the home-screen widget
/// current, and opens the screen a widget tap asked for.
class TasksHooks extends ConsumerStatefulWidget {
  const TasksHooks({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<TasksHooks> createState() => _TasksHooksState();
}

class _TasksHooksState extends ConsumerState<TasksHooks> with WidgetsBindingObserver {
  StreamSubscription<void>? _actions;
  StreamSubscription<void>? _links;
  StreamSubscription<ZtPlaceEvent>? _places;
  Timer? _widgetDebounce;
  Timer? _circleDebounce;
  Timer? _circleHourly;
  bool _applying = false;
  bool _loaded = false;

  bool get _platform => ref.read(platformHooksEnabledProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_platform) {
      _actions = NotificationService.instance.actionQueued.listen((_) => _applyPending());
      // Shared-list invites opened from a message or a scanned QR code.
      _links = IncomingLinks.instance.arrived.listen((_) => _takeLinks());
      // Location reminders: fired, "Done" and taps, also those queued while
      // the app was closed or locked.
      _places = ref.read(ztPlaceRemindersProvider).events.listen(_onPlaceEvent);
      WidgetsBinding.instance.addPostFrameCallback((_) => _collectPlaces());
      WidgetsBinding.instance.addPostFrameCallback((_) => _takeLinks());
      WidgetsBinding.instance.addPostFrameCallback((_) => _takeKeyboardPick());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _onTasksChanged());
  }

  String? _widgetLanguage;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Settings → Language changed: write the widget again in the new one.
    final language = context.l10n.localeName;
    if (_widgetLanguage != null && _widgetLanguage != language) {
      _scheduleWidgetWrite();
      unawaited(NotificationService.instance.refreshLanguage().catchError((Object _) {}));
    }
    _widgetLanguage = language;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _actions?.cancel();
    _links?.cancel();
    _places?.cancel();
    _widgetDebounce?.cancel();
    _circleDebounce?.cancel();
    _circleHourly?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_applyPending());
      unawaited(_collectPlaces());
    }
  }

  bool _sharedApplied = false;

  void _onTasksChanged() {
    if (!mounted) return;
    final manager = ref.read(taskManagerProvider);
    if (manager.isLoading) return;
    if (manager.sharedReady && !_sharedApplied) {
      // Taps on shared-list tasks waited for those lists to be read.
      _sharedApplied = true;
      if (_loaded) {
        unawaited(_applyPending());
        _openWidgetLaunch();
      }
    }
    if (!_loaded) {
      _loaded = true;
      unawaited(_applyPending());
      _openWidgetLaunch();
      unawaited(_takeAction());
    }
    _scheduleWidgetWrite();
  }

  Future<void> _applyPending() async {
    if (!_platform || _applying || !mounted) return;
    final manager = ref.read(taskManagerProvider);
    if (manager.isLoading) return;
    _applying = true;
    try {
      const store = PendingActionsStore();
      final actions = await store.pending();
      if (actions.isEmpty || !mounted || manager.isLoading) return;
      // Each one leaves the queue as soon as it is saved: a lock or failed
      // write keeps the rest for the next unlock, and nothing is replayed.
      final changed = await manager.applyPendingActions(
        actions,
        onDone: (action) => store.acknowledge([action]),
      );
      if (changed > 0 && mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(context.l10n.savedChanges(changed)),
        ));
      }
    } on Object catch (e) {
      debugPrint('Pending task actions not applied: $e');
    } finally {
      _applying = false;
    }
  }

  Future<void> _collectPlaces() async {
    if (!_platform || !mounted) return;
    try {
      await ref.read(placeRemindersProvider.notifier).forgetFiredWhileLocked();
      await ref.read(ztPlaceRemindersProvider).collect();
    } on Object catch (e) {
      debugPrint('Place reminder events not read: $e');
    }
  }

  Future<void> _onPlaceEvent(ZtPlaceEvent e) async {
    if (!mounted) return;
    await ref.read(placeRemindersProvider.notifier).handle(e);
    if (!mounted) return;
    if (e.type == ZtPlaceEventType.done) unawaited(_applyPending());
    if (e.type == ZtPlaceEventType.tap && e.payload.isNotEmpty) {
      ref.read(widgetLaunchProvider.notifier).set(Uri(scheme: 'zerotrusttasks', host: 'task', queryParameters: {'id': e.payload}));
    }
  }

  Future<void> _takeLinks() async {
    final links = await IncomingLinks.instance.take();
    for (final link in links) {
      if (!mounted) return;
      await joinSharedList(context, initialLink: link);
    }
  }

  /// Keeps lists shown in a ZT Family circle up to date there (see
  /// [FamilyCircleLists]): after changes, and hourly so done tasks leave the
  /// hub after a week.
  void _syncCircles() {
    if (!_platform || !mounted) return;
    _circleHourly ??= Timer.periodic(const Duration(hours: 1), (_) => _syncCircles());
    _circleDebounce?.cancel();
    _circleDebounce = Timer(const Duration(seconds: 2), () async {
      if (!mounted) return;
      final state = ref.read(ztFamilySpacesProvider);
      final manager = ref.read(taskManagerProvider);
      final lists = ref.read(taskListProvider);
      if (!state.ready || state.entries.isEmpty || manager.isLoading || !lists.isLoaded) return;
      try {
        await FamilyCircleLists.sync(
          ref.read(ztFamilySpacesProvider.notifier),
          state,
          lists: lists.lists,
          tasks: manager.tasks,
          inList: (list, task) => lists.contains(list, task.listId),
          now: DateTime.now(),
        );
      } on Object catch (e) {
        debugPrint('Family circle not updated: $e');
      }
    });
  }

  void _scheduleWidgetWrite() {
    if (!_platform || !HomeWidgetService.isSupported) return;
    _widgetDebounce?.cancel();
    _widgetDebounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      final settings = ref.read(settingsProvider);
      final lists = ref.read(taskListProvider);
      final now = DateTime.now();
      Map<String, WidgetContent> scopesAt(DateTime at) => HomeWidgetService.scopesFor(
            tasks: ref.read(taskManagerProvider).tasks,
            lists: lists.lists,
            showTasks: settings.widgetShowTasks,
            now: at,
            resolveList: (id) => lists.byId(id).id,
          );
      unawaited(const HomeWidgetService().writeScopes(
        scopes: scopesAt(now),
        // What the widgets switch to after midnight, so Today stays right
        // while the app is closed.
        scopesTomorrow: scopesAt(DateTime(now.year, now.month, now.day + 1)),
        // And the rest of the week, for when it stays closed longer.
        scopesLater: {
          for (var i = 2; i <= HomeWidgetService.daysAhead; i++)
            if (DateTime(now.year, now.month, now.day + i) case final day) day: scopesAt(day),
        },
        day: now,
        lists: lists.lists,
        showTasks: settings.widgetShowTasks,
        defaultListId: settings.widgetListId,
      ));
    });
  }

  /// Tasks of shared lists someone else just assigned to this account: a
  /// notification each, once.
  Future<void> _announceAssignments(SharedListsState shared) async {
    if (!_platform || !shared.ready) return;
    final me = ref.read(sharedListsProvider.notifier).myUserId;
    if (me.isEmpty) return;
    final prefs = ref.read(sharedPreferencesProvider);
    final seen = (prefs.getStringList(_assignedSeenKey) ?? const <String>[]).toSet();
    final fresh = newAssignments(shared.tasks, myUserId: me, seen: seen, now: DateTime.now());
    if (fresh.isEmpty) return;
    final names = <String, String>{
      for (final l in shared.lists)
        for (final m in l.shared?.members ?? const []) m.userId: m.name,
    };
    for (final t in fresh) {
      await NotificationService.instance.showAssigned(t, names[t.assignedBy] ?? '?');
    }
    final kept = [...seen, ...fresh.map(assignmentKey)];
    await prefs.setStringList(_assignedSeenKey, kept.length > 300 ? kept.sublist(kept.length - 300) : kept);
  }

  static const _assignedSeenKey = 'assigned_tasks_announced';

  /// ZT Keyboard's "Insert from ZT apps" key: pick a task's title, due
  /// date, checklist or links for the keyboard to type. Only reached once
  /// the vault is unlocked.
  Future<void> _takeKeyboardPick() async {
    if (!await KeyboardPick.requested() || !mounted) return;
    final wantItem = await KeyboardPick.wantsItem();
    if (!mounted) return;
    final picked = await Navigator.of(
      context,
    ).push<PickedText>(MaterialPageRoute(builder: (_) => PickForKeyboardPage(wantItem: wantItem)));
    await KeyboardPick.finish(picked?.text, itemId: picked?.task.id, title: picked?.task.title);
  }

  /// An action ZT Assist handed over ("add a task", "mark a task done"):
  /// shown filled in once the tasks are open, saved only on a tap, and
  /// answered, which closes this screen and returns to ZT Assist.
  Future<void> _takeAction() async {
    final actions = ZtActions.instance;
    final call = await actions.incoming();
    if (call == null || !mounted) return;
    final manager = ref.read(taskManagerProvider);
    // Shared tasks and the lists are read on their own, after the private
    // tasks: acting before them would miss a shared task or a named list.
    // Not waited for longer than a few seconds, so an account without them
    // (or no network) still gets its answer.
    for (var i = 0; i < 50 && !(manager.sharedReady && ref.read(taskListProvider).isLoaded); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
    }
    final navigator = Navigator.of(context);
    ZtActionResult result;
    try {
      result = await runTaskAction(
        context,
        call,
        tasks: manager.tasks,
        lists: ref.read(taskListProvider).lists,
        openEditor: (draft) async =>
            await navigator.push<bool>(
              MaterialPageRoute(builder: (_) => AddTaskScreen(draft: draft)),
            ) ==
            true,
        // Done elsewhere while the question was open: left done, not
        // flipped back to open.
        complete: (id) async {
          final now = manager.tasks.where((task) => task.id == id).firstOrNull;
          if (now == null || now.isCompleted) return;
          await manager.toggleTaskComplete(id);
        },
      );
    } on Object {
      result = const ZtActionResult(ZtActionStatus.failed);
    }
    await actions.answer(result);
  }

  void _openWidgetLaunch() {
    if (!mounted || ref.read(taskManagerProvider).isLoading) return;
    final manager = ref.read(taskManagerProvider);
    final waiting = ref.read(widgetLaunchProvider);
    if (waiting == null) return;
    if (waiting.host == 'task' &&
        !manager.sharedReady &&
        !manager.tasks.any((t) => t.id == waiting.queryParameters['id'])) {
      return; // maybe a shared list's task: opened once shared lists are read
    }
    final uri = ref.read(widgetLaunchProvider.notifier).take();
    if (uri == null) return;
    final navigator = Navigator.of(context);
    if (uri.host == 'new-task') {
      // From a list's or Starred widget: the new task goes there.
      showQuickAdd(
        context,
        listId: uri.queryParameters['list'],
        starred: uri.queryParameters['starred'] == '1',
      );
    } else if (uri.host == 'shared') {
      // Text shared from another app: the editor opens filled in, and
      // nothing is saved until Save.
      final draft = sharedTaskDraft(
        subject: uri.queryParameters['subject'],
        text: uri.queryParameters['text'],
        due: uri.queryParameters['due'],
      );
      navigator.push(MaterialPageRoute<void>(builder: (_) => AddTaskScreen(draft: draft)));
    } else if (uri.host == 'task') {
      final id = uri.queryParameters['id'];
      final task = ref.read(taskManagerProvider).tasks.where((t) => t.id == id).firstOrNull;
      if (task != null) {
        navigator.push(MaterialPageRoute<void>(builder: (_) => TaskDetailsScreen(task: task)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sharedListsProvider, (_, shared) => _announceAssignments(shared));
    ref.listen(taskManagerProvider, (_, _) {
      _onTasksChanged();
      _syncCircles();
    });
    if (_platform) ref.listen(ztFamilySpacesProvider, (_, _) => _syncCircles());
    // Keeps the phone's place alerts in step with the tasks.
    ref.watch(placeRemindersProvider);
    ref.listen(taskListProvider, (_, _) {
      _scheduleWidgetWrite();
      _syncCircles();
    });
    ref.listen(settingsProvider, (_, _) => _scheduleWidgetWrite());
    ref.listen(widgetLaunchProvider, (_, uri) {
      if (uri != null) WidgetsBinding.instance.addPostFrameCallback((_) => _openWidgetLaunch());
    });
    return widget.child;
  }
}
