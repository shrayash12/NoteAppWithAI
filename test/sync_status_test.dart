import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/models/note_conflict.dart';
import 'package:smartnotes_app/models/sync_status.dart';
import 'package:smartnotes_app/services/network_monitor.dart';
import 'package:smartnotes_app/utils/conflict_merge.dart';

SyncStatus status({
  bool isGuest = false,
  bool pending = false,
  bool? online = true,
  Duration waiting = Duration.zero,
  bool failed = false,
  bool conflict = false,
}) =>
    deriveSyncStatus(SyncFacts(
      isGuest: isGuest,
      hasUnconfirmedChanges: pending,
      isOnline: online,
      waiting: waiting,
      failed: failed,
      hasConflict: conflict,
    ));

void main() {
  group('deriveSyncStatus', () {
    test('a note with nothing unconfirmed is synced', () {
      expect(status(), SyncStatus.synced);
    });

    test('unconfirmed changes are never "synced", whatever the network says', () {
      for (final online in [true, false, null]) {
        expect(status(pending: true, online: online), isNot(SyncStatus.synced));
      }
    });

    test('online with fresh changes: syncing', () {
      expect(status(pending: true), SyncStatus.syncing);
    });

    test('online but waiting a long time: pending, not syncing', () {
      expect(status(pending: true, waiting: const Duration(seconds: 30)),
          SyncStatus.pending);
    });

    test('offline: waiting for network, changes are kept', () {
      expect(status(pending: true, online: false), SyncStatus.waitingForNetwork);
    });

    test('network not checked yet: saved on the device', () {
      expect(status(pending: true, online: null), SyncStatus.localSaved);
    });

    test('guests only ever have local notes', () {
      expect(status(isGuest: true), SyncStatus.localSaved);
      expect(status(isGuest: true, pending: true), SyncStatus.localSaved);
    });

    test('failed beats pending and synced', () {
      expect(status(failed: true, pending: true), SyncStatus.failed);
      expect(status(failed: true), SyncStatus.failed);
    });

    test('conflict beats everything', () {
      expect(status(conflict: true, failed: true, pending: true, online: false),
          SyncStatus.conflict);
      expect(status(conflict: true, isGuest: true), SyncStatus.conflict);
    });
  });

  group('SyncSummary.overall', () {
    test('most urgent first', () {
      expect(const SyncSummary(conflicts: 1, failed: 1, pending: 1).overall,
          SyncStatus.conflict);
      expect(const SyncSummary(failed: 1, pending: 1).overall, SyncStatus.failed);
      expect(const SyncSummary(pending: 2, isOnline: false).overall,
          SyncStatus.waitingForNetwork);
      expect(const SyncSummary(pending: 2, isOnline: true, isSyncing: true).overall,
          SyncStatus.syncing);
      expect(const SyncSummary(pending: 2, isOnline: true).overall,
          SyncStatus.pending);
      expect(const SyncSummary().overall, SyncStatus.synced);
    });
  });

  group('NetworkMonitor', () {
    test('reports what the probe says and notifies on change', () async {
      var online = false;
      final monitor = NetworkMonitor(probe: () async => online);
      var notified = 0;
      monitor.addListener(() => notified++);

      expect(monitor.isOnline, isNull);
      await monitor.check();
      expect(monitor.isOnline, isFalse);
      await monitor.check();
      expect(notified, 1); // unchanged result: no notification

      online = true;
      await monitor.check();
      expect(monitor.isOnline, isTrue);
      expect(notified, 2);
    });

    test('a failing probe counts as offline', () async {
      final monitor = NetworkMonitor(probe: () async => throw Exception('x'));
      await monitor.check();
      expect(monitor.isOnline, isFalse);
    });

    test('the cloud answering proves we are online', () {
      final monitor = NetworkMonitor(probe: () async => false);
      monitor.report(true);
      expect(monitor.isOnline, isTrue);
    });
  });

  group('Merge draft', () {
    ConflictSide side({String title = 'T', String content = '', List<ChecklistItem>? items}) =>
        ConflictSide(title: title, content: content, checklistItems: items);

    test('identical text is not doubled', () {
      expect(buildMergeDraft(side(content: 'a'), side(content: 'a')).content, 'a');
    });

    test('different text keeps both, current first', () {
      final draft = buildMergeDraft(side(content: 'one'), side(content: 'two'));
      expect(draft.content, 'one\n\ntwo');
    });

    test('text that contains the other keeps the longer', () {
      expect(buildMergeDraft(side(content: 'hello world'), side(content: 'hello')).content,
          'hello world');
      expect(buildMergeDraft(side(content: 'hello'), side(content: 'hello world')).content,
          'hello world');
    });

    test('an empty side adds nothing', () {
      expect(buildMergeDraft(side(content: 'x'), side()).content, 'x');
      expect(buildMergeDraft(side(), side(content: 'y')).content, 'y');
    });

    test('checklists combine by item and keep ticks from either side', () {
      final a = ChecklistItem(id: '1', text: 'milk', isChecked: false);
      final aTicked = ChecklistItem(id: '1', text: 'milk', isChecked: true);
      final b = ChecklistItem(id: '2', text: 'eggs', isChecked: false);
      final draft = buildMergeDraft(side(items: [a]), side(items: [aTicked, b]));
      expect(draft.checklistItems!.map((i) => i.id), ['1', '2']);
      expect(draft.checklistItems!.first.isChecked, isTrue);
    });
  });

  group('Conflict side', () {
    test('applying a side keeps attachments and the folder', () {
      final note = Note(
        id: 'n',
        title: 'old',
        content: 'old',
        type: NoteType.text,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        folderId: 'work',
        imagePath: '/img.jpg',
      );
      final applied =
          const ConflictSide(title: 'new', content: 'new text').applyTo(note);
      expect(applied.title, 'new');
      expect(applied.content, 'new text');
      expect(applied.folderId, 'work');
      expect(applied.imagePath, '/img.jpg');
      expect(applied.deletedAt, isNull);
    });

    test('a side that deleted the note puts it in Trash', () {
      final note = Note(
        id: 'n',
        title: 't',
        type: NoteType.text,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );
      final applied = ConflictSide(
              title: 't', content: '', deletedAt: DateTime(2026, 2, 1))
          .applyTo(note);
      expect(applied.isDeleted, isTrue);
      // Asking for it kept is possible too.
      expect(ConflictSide(title: 't', content: '', deletedAt: DateTime(2026))
          .applyTo(note, keepDeleted: false).isDeleted, isFalse);
    });
  });
}
