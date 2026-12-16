import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zero_trust_tasks/l10n/l10n.dart';
import 'package:zt_suite_items/zt_suite_items.dart';

/// The sibling apps Tasks reads: a note in ZT Notes or a person in ZT
/// Contacts that a task links to, and the times ZT Calendar's Planner set
/// aside for a task. Tasks only ever reads them.
enum LinkedApp {
  notes('notes', 'dev.sagron.zerotrustnotes', 'ZT Notes'),
  contacts('contacts', 'dev.sagron.zerotrustcontacts', 'ZT Contacts'),
  calendar('calendar', 'dev.sagron.zerotrustcalendar', 'ZT Calendar');

  const LinkedApp(this.appId, this.androidPackage, this.label);

  /// The app's id: its HKDF label and `vault_items.app` value.
  final String appId;
  final String androidPackage;
  final String label;
}

/// The other apps' keys for the unlocked account, by app id, derived from
/// the account key at unlock (see AppGate) and zeroed when the vault locks.
final linkedKeysProvider =
    NotifierProvider<ZtSiblingKeys, Map<String, Uint8List>>(
      () => ZtSiblingKeys({for (final app in LinkedApp.values) app.appId}),
    );

/// Tasks' own encrypted copy of a sibling app's items (`tasks_notes`,
/// `tasks_contacts`, `tasks_calendar`), opened with that app's key and kept
/// up to date from the account, read only. Separate from the other app's
/// own file; deleting it loses nothing.
final linkedMirrorProvider = FutureProvider.family<ZtSiblingMirror, LinkedApp>(
  (ref, app) => openSiblingMirror(
    ref,
    reader: 'tasks',
    appId: app.appId,
    key: ref.watch(linkedKeysProvider.select((m) => m[app.appId])),
  ),
);

/// [app]'s items as Tasks' mirror holds them, kept current.
Stream<List<LocalItem>> linkedItems(Ref ref, LinkedApp app) async* {
  final mirror = await ref.watch(linkedMirrorProvider(app).future);
  yield* mirror.watch();
}

/// ZT Notes notes (not trashed), newest first. Empty until the first pull.
final linkedNotesProvider = StreamProvider<List<SuiteNote>>((ref) async* {
  await for (final items in linkedItems(ref, LinkedApp.notes)) {
    yield [
      for (final i in items)
        if (SuiteNote.fromItem(i.itemId, i.json, i.updatedAt) case final note?
            when !note.trashed)
          note,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }
});

/// ZT Contacts contacts, by name.
final linkedContactsProvider = StreamProvider<List<SuiteContact>>((ref) async* {
  await for (final items in linkedItems(ref, LinkedApp.contacts)) {
    yield [for (final i in items) ?SuiteContact.fromItem(i.itemId, i.json)]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }
});

/// How Tasks shows a linked note: the first line of the text that isn't
/// the title, under it.
extension LinkedNoteText on SuiteNote {
  /// The title, else the first line, else "Untitled note" in the app's
  /// language.
  String get shownTitle => displayTitle(currentL10n.untitledNote);

  String get preview {
    final shown = shownTitle;
    for (final line in text.split('\n')) {
      final t = line.trim();
      if (t.isNotEmpty && t != shown) return t;
    }
    return '';
  }
}

/// How Tasks shows a linked person: a phone number or email under the name.
extension LinkedContactText on SuiteContact {
  String get detail => phones.isNotEmpty
      ? phones.first
      : (emails.isNotEmpty ? emails.first : '');
}
