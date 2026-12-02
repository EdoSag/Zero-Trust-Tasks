import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zero_trust_tasks/app/tasks_hooks.dart';
import 'package:zero_trust_tasks/components/task_list_bar.dart';
import 'package:zero_trust_tasks/data/task_collections.dart';
import 'package:zero_trust_tasks/globals/providers.dart';
import 'package:zero_trust_tasks/legacy/legacy_tasks_crypto.dart';
import 'package:zero_trust_tasks/legacy/legacy_tasks_import.dart';
import 'package:zero_trust_tasks/legacy/legacy_tasks_source.dart';
import 'package:zero_trust_tasks/main.dart';
import 'package:zero_trust_tasks/suite/linked_apps.dart';
import 'package:zero_trust_tasks/models/task.dart';

import 'support/fake_account_backend.dart';
import 'support/fake_sync_backend.dart';

const email = 'edo@example.com';
const password = 'correct horse battery';
const pepper = 'test-pepper-1234567890';
const fast = KdfParams(iterations: 1000);
final legacySalt = base64Url.encode(List<int>.generate(16, (i) => 200 - i)).replaceAll('=', '');


class FakeLegacySource implements LegacyTasksSource {
  LegacyTasksData data = const LegacyTasksData();
  int reads = 0;
  @override
  Future<LegacyTasksData> read() async {
    reads++;
    return data;
  }
}

Map<String, dynamic> oldTask(String id, String title) => {
      'id': id,
      'title': title,
      'priority': 'medium',
      'isCompleted': false,
      'createdAt': '2026-01-01T10:00:00.000',
      'updatedAt': '2026-01-02T10:00:00.000',
    };

void main() {
  late ProviderContainer container;
  late FakeAccountBackend backend;
  late FakeSyncBackend server;
  late FakeLegacySource legacy;

  late InMemoryPreferencesStore prefsStore;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // The intro pages have been seen (one test clears this), and this
    // phone has had an account before, so the sign-in form comes first
    // (one test clears that, too).
    prefsStore = InMemoryPreferencesStore()
      ..values['onboarding_seen'] = 'true'
      ..values['had_account'] = 'true';
    final prefs = await SharedPreferences.getInstance();
    server = FakeSyncBackend();
    legacy = FakeLegacySource();
    container = ProviderContainer(
      overrides: [
        ztAppConfigProvider.overrideWithValue(tasksAppConfig),
        sharedPreferencesProvider.overrideWithValue(prefs),
        remindersEnabledProvider.overrideWithValue(false),
        ztSyncBackendProvider.overrideWithValue(server),
        ztDeviceIdStoreProvider.overrideWithValue(InMemoryDeviceIdStore()..id = 'test-device'),
        ztPreferencesStoreProvider.overrideWithValue(prefsStore),
        platformHooksEnabledProvider.overrideWithValue(false),
        ztLocalStoreProvider.overrideWith((ref) async {
          final appKey = ref.watch(
            vaultControllerProvider.select((v) => v is VaultUnlocked ? v.appKey : null),
          );
          if (appKey == null) throw const VaultIsLocked();
          final store = await ZtLocalStore.open(appKey: appKey);
          ref.onDispose(store.close);
          return store;
        }),
        // The key store of a phone with no screen lock.
        ztLocalVaultProvider.overrideWithValue(
          LocalVault(keyStore: InMemoryLocalVaultKeyStore(), params: fast),
        ),
        accountServiceProvider.overrideWith(
          (ref) => AccountService(backend, params: fast, legacyParams: fast),
        ),
        legacyTasksSourceProvider.overrideWithValue(legacy),
        legacyTasksPepperProvider.overrideWithValue(pepper),
        legacyTasksKdfParamsProvider.overrideWithValue(fast),
      ],
    );
    backend = FakeAccountBackend();
  });

  tearDown(() => container.dispose());

  /// Crypto and the database run on real timers; let them finish, and let
  /// page transitions finish too.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// Locks (cancelling the auto-lock and sync timers) and closes the app.
  Future<void> finish(WidgetTester tester) async {
    container.read(vaultControllerProvider.notifier).lock();
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  }

  Future<void> start(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(500, 1000));
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const ZeroTrustTasksApp()),
    );
    // Reads whether the intro pages were seen.
    await settle(tester);
  }

  Future<void> signIn(WidgetTester tester) async {
    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), email);
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), password);
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await settle(tester);
  }

  Future<void> confirmRecoveryKey(WidgetTester tester) async {
    expect(find.text('Save your recovery key'), findsOneWidget);
    await tester.tap(find.text('I saved my recovery key somewhere safe'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await settle(tester);
  }

  Future<void> openTasksTab(WidgetTester tester) async {
    await tester.tap(find.text('Tasks').last);
    await settle(tester);
  }

  /// A user of the pre-core Tasks app, as their first core sign-in left the
  /// account (every pre-core account was upgraded before Core retired the
  /// raw-password sign-in, Z21): the old unpeppered PBKDF2 key is the data
  /// key (`legacy_dek`) and the auth password is the derived secret. Their
  /// tasks are still encrypted with the old peppered key, on the phone or
  /// in the old cloud table. Returns that peppered key.
  Future<List<int>> givenPreCoreAccount() async {
    final keys = await KeyHierarchy.migrateLegacyAccount(
      password: password,
      legacySalt: legacySalt,
      salt: await Kdf.saltForEmail(email),
      legacyParams: fast,
      params: fast,
    );
    backend.authPasswords[email] = keys.authSecret;
    backend.profiles[email] = ProfileRecord(
      legacySalt: legacySalt,
      authUpgraded: true,
      keys: StoredKeys(
        kdfSalt: Uint8List.fromList(keys.stored.kdfSalt),
        kdfParams: keys.stored.kdfParams.toJson(),
        wrappedDek: keys.stored.wrappedDek,
        recoveryWrappedDek: keys.stored.recoveryWrappedDek,
        legacyDek: true,
      ),
    );
    final key = await LegacyTasksCrypto.deriveKey(
      password: password,
      pepper: pepper,
      salt: legacySalt,
      params: fast,
    );
    return key;
  }

  testWidgets('new account: recovery key first, then the app; lock and unlock', (tester) async {
    await start(tester);
    await tester.tap(find.text('Create a Zero-Trust account'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), email);
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), password);
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), password);
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await settle(tester);
    expect(container.read(vaultControllerProvider), isA<VaultLocked>());
    await confirmRecoveryKey(tester);

    expect(find.text('Zero-Trust Tasks'), findsOneWidget);
    expect(container.read(legacyTasksImportProvider), isA<LegacyImportDone>());
    expect(legacy.reads, 0, reason: 'a core account has no pre-core data');

    container.read(vaultControllerProvider.notifier).lock();
    await settle(tester);
    expect(find.text('Zero-Trust Tasks is locked'), findsOneWidget);
    await tester.enterText(find.byType(TextField), password);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    await settle(tester);
    expect(find.text('Zero-Trust Tasks'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('use without an account: tasks are kept on the phone, nothing reaches the server', (
    tester,
  ) async {
    prefsStore.values.remove('had_account');
    await start(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Use without an account'));
    await settle(tester);

    expect(find.text('Zero-Trust Tasks'), findsOneWidget);
    expect((container.read(vaultControllerProvider) as VaultUnlocked).local, isTrue);
    expect(backend.currentUserId, isNull);
    expect(backend.authPasswords, isEmpty);
    expect(container.read(linkedKeysProvider), isEmpty, reason: 'no other apps to link to');
    expect(container.read(legacyTasksImportProvider), isA<LegacyImportDone>());
    expect(legacy.reads, 0);

    await container.read(taskManagerProvider).addTask(Task.create(title: 'Buy milk'));
    await settle(tester);
    expect(server.rows, isEmpty, reason: 'nothing leaves the phone');
    expect(container.read(ztSyncControllerProvider).error, isNull);

    // Nothing locks this vault by itself (no screen lock, no passcode), so
    // stop the idle timer instead of locking before the app closes.
    await tester.runAsync(() => container.read(ztAutoLockProvider.notifier).set(null));
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  });

  testWidgets('first launch shows the intro pages once, then sign-in', (tester) async {
    prefsStore.values.remove('onboarding_seen');
    await start(tester);
    expect(find.text('Create a Zero-Trust account'), findsNothing);
    await tester.tap(find.text('Skip'));
    await settle(tester);
    expect(find.text('Create a Zero-Trust account'), findsOneWidget);
    expect(prefsStore.values['onboarding_seen'], 'true');
    await finish(tester);
  });

  testWidgets('Hebrew: Settings → Language turns the app right-to-left', (tester) async {
    await start(tester);
    await tester.tap(find.text('Create a Zero-Trust account'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), email);
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), password);
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), password);
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await settle(tester);
    await confirmRecoveryKey(tester);

    await container.read(ztLanguageProvider.notifier).set(ZtLanguages.hebrew);
    await settle(tester);
    expect(prefsStore.values['language'], 'he');

    // The bottom bar reads right to left: Dashboard, Tasks, Settings.
    final dashboard = tester.getCenter(find.text('לוח בקרה').last);
    final tasks = tester.getCenter(find.text('משימות').last);
    final settings = tester.getCenter(find.text('הגדרות').last);
    expect(dashboard.dx, greaterThan(tasks.dx));
    expect(tasks.dx, greaterThan(settings.dx));

    await tester.tap(find.text('משימות').last);
    await settle(tester);
    // "New task" sits bottom-left, the end side in Hebrew.
    final fab = tester.getCenter(find.text('משימה חדשה'));
    expect(fab.dx, lessThan(250));

    // Quick add reads Hebrew dates and answers in Hebrew.
    await tester.tap(find.text('משימה חדשה'));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'משימה חדשה'), 'חלב מחר ב-18');
    await tester.pump();
    expect(find.text('מחר 18:00'), findsOneWidget);
    expect(find.text('כותרת: חלב'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('lists: make one, add a task to it, star it, see it under Starred', (tester) async {
    await start(tester);
    await tester.tap(find.text('Create a Zero-Trust account'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), email);
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), password);
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), password);
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await settle(tester);
    await confirmRecoveryKey(tester);
    await openTasksTab(tester);
    await tester.dragUntilVisible(find.text('New list'), find.byType(TaskListBar), const Offset(-200, 0));
    await tester.tap(find.text('New list'));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'List name'), 'Groceries');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await settle(tester);
    expect(find.text('Groceries 0'), findsOneWidget);

    await tester.tap(find.text('New Task'));
    await settle(tester);
    // Quick add: one line, the date and time are read from it.
    expect(find.text('List: Groceries'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'New task'), 'Milk tomorrow 6pm');
    await tester.pump();
    expect(find.text('Tomorrow 18:00'), findsOneWidget);
    expect(find.text('Title: Milk'), findsOneWidget);
    await tester.tap(find.byTooltip('Star'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await settle(tester);

    expect(find.text('Groceries 1'), findsOneWidget);
    expect(find.text('Milk'), findsOneWidget);
    final added = container.read(taskManagerProvider).tasks.single;
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    expect(added.dueDate, DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 18));
    expect(added.reminderAt, added.dueDate);
    await tester.tap(find.text('My Tasks 0'));
    await settle(tester);
    expect(find.text('Milk'), findsNothing);
    await tester.dragUntilVisible(find.text('Starred 1'), find.byType(TaskListBar), const Offset(200, 0));
    await tester.tap(find.text('Starred 1'));
    await settle(tester);
    expect(find.text('Milk'), findsOneWidget);

    // Stored encrypted and pushed like any task.
    final milk = container.read(taskManagerProvider).tasks.single;
    final groceries = container.read(taskListProvider).lists.last;
    expect(milk.listId, groceries.id);
    expect(milk.starred, isTrue);
    expect(server.rows.keys, contains('tasks/${groceries.id}'));

    // "More options" carries what was typed into the full editor, which is
    // also where a note or contact can be linked.
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    await tester.tap(find.text('New Task'));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'New task'), 'Report every week !high');
    await tester.pump();
    await tester.tap(find.text('More options'));
    await settle(tester);
    expect(find.widgetWithText(TextFormField, 'Report'), findsOneWidget);
    expect(find.text('Save Task'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Link a note'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('Link a contact'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('dashboard: a deleted task leaves Recent Tasks and the counts; the snackbar goes away', (tester) async {
    await start(tester);
    await tester.tap(find.text('Create a Zero-Trust account'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), email);
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), password);
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), password);
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await settle(tester);
    await confirmRecoveryKey(tester);
    final manager = container.read(taskManagerProvider);
    for (final title in ['Keep me', 'Delete me', 'Archive me']) {
      unawaited(manager.addTask(Task.create(title: title)));
      await settle(tester);
    }
    await tester.scrollUntilVisible(find.text('Delete me'), 300, scrollable: find.byType(Scrollable).first);
    expect(manager.totalTasks, 3);

    // Delete from the task's own page, as on the phone.
    await tester.tap(find.text('Delete me'));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.more_vert));
    await settle(tester);
    await tester.tap(find.text('Delete').last);
    await settle(tester);
    expect(find.text('Task deleted'), findsOneWidget);
    expect(find.text('Delete me'), findsNothing);
    expect(find.text('Keep me'), findsOneWidget);

    // The snackbar has an Undo button and still times out.
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.text('Task deleted'), findsNothing);

    unawaited(manager.archiveTask(manager.tasks.firstWhere((t) => t.title == 'Archive me').id));
    await settle(tester);
    expect(find.text('Archive me'), findsNothing);
    expect(manager.totalTasks, 1);
    expect(manager.pendingTasksCount, 1);

    // Archiving finished work keeps it in the Insights history.
    final keep = manager.tasks.firstWhere((t) => t.title == 'Keep me').id;
    unawaited(manager.toggleTaskComplete(keep));
    await settle(tester);
    unawaited(manager.archiveTask(keep));
    await settle(tester);
    expect(manager.completedTasksCount, 0);
    expect(manager.completedEverCount, 1);
    await finish(tester);
  });

  testWidgets('touches on pushed screens keep auto-lock from firing', (tester) async {
    await start(tester);
    await tester.tap(find.text('Create a Zero-Trust account'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), email);
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), password);
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), password);
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await settle(tester);
    await confirmRecoveryKey(tester);
    await tester.runAsync(() => container.read(ztAutoLockProvider.notifier).set(const Duration(minutes: 1)));

    // An editor-like screen pushed over the app.
    tester.state<NavigatorState>(find.byType(Navigator).first).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(body: Center(child: TextButton(onPressed: () {}, child: const Text('Edit')))),
      ),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.text('Edit'));
      await tester.pump(const Duration(seconds: 40));
    }
    expect(container.read(vaultControllerProvider), isA<VaultUnlocked>());

    // Idle for the full minute: it locks, and the pushed screen is gone.
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(container.read(vaultControllerProvider), isA<VaultLocked>());
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Zero-Trust Tasks is locked'), findsOneWidget);
    await finish(tester);
    await tester.pump(const Duration(seconds: 10)); // a sync retry timer
  });

  testWidgets('pre-core user on the same phone: signs in and sees their tasks, synced', (
    tester,
  ) async {
    final key = await tester.runAsync(givenPreCoreAccount);
    legacy.data = LegacyTasksData(
      localTasksBlob: await tester.runAsync(() => LegacyTasksCrypto.encrypt(
            jsonEncode([oldTask('a', 'Buy milk'), oldTask('b', 'Call the bank')]),
            key!,
          )),
      storedKey: key,
      salts: [legacySalt],
    );

    await start(tester);
    await signIn(tester);
    await openTasksTab(tester);

    expect(find.text('Buy milk'), findsOneWidget);
    expect(find.text('Call the bank'), findsOneWidget);
    expect(find.byType(MaterialBanner), findsNothing);

    // The account keeps its pre-core key, so the other Zero-Trust apps keep
    // reading their data.
    final profile = backend.profiles[email]!;
    expect(profile.keys!.legacyDek, isTrue);
    expect(profile.authUpgraded, isTrue);
    expect(backend.authPasswords[email], isNot(password), reason: 'the raw password is retired');

    // Moved into the synced store and uploaded, encrypted, for other devices.
    await settle(tester);
    expect(server.rows.keys, containsAll(['tasks/a', 'tasks/b']));

    // Once per device: running again doesn't read the old data again.
    final reads = legacy.reads;
    await tester.runAsync(() => container.read(legacyTasksImportProvider.notifier).retry());
    expect(legacy.reads, reads);

    // After a lock (this test store is in memory, so it comes back from the
    // server) the tasks are still there.
    container.read(vaultControllerProvider.notifier).lock();
    await settle(tester);
    await tester.enterText(find.byType(TextField), password);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    await settle(tester);
    await openTasksTab(tester);
    expect(find.text('Buy milk'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('pre-core user on a new phone: asks for the password once', (tester) async {
    final key = await tester.runAsync(givenPreCoreAccount);
    legacy.data = LegacyTasksData(
      cloudTasksBlob: await tester.runAsync(
        () => LegacyTasksCrypto.encrypt(jsonEncode([oldTask('c', 'Renew passport')]), key!),
      ),
      salts: [legacySalt],
    );

    await start(tester);
    await signIn(tester);
    await openTasksTab(tester);

    expect(find.text('Renew passport'), findsNothing);
    expect(find.text('Enter password'), findsOneWidget);

    await tester.tap(find.text('Enter password'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'not it');
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await settle(tester);
    expect(container.read(legacyTasksImportProvider), isA<LegacyImportNeedsPassword>());
    expect(find.textContaining('didn\'t open your earlier tasks'), findsOneWidget);

    await tester.tap(find.text('Enter password'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.widgetWithText(TextField, 'Password'), password);
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await settle(tester);

    expect(find.text('Renew passport'), findsOneWidget);
    expect(find.byType(MaterialBanner), findsNothing);
    final store = container.read(tasksStoreProvider)!;
    expect((await tester.runAsync(() => tasksCollection.list(store)))!.single.title, 'Renew passport');
    await finish(tester);
  });
}
