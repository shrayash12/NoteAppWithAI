import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:smartnotes_app/l10n/app_localizations.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/models/note_conflict.dart';
import 'package:smartnotes_app/models/sync_status.dart';
import 'package:smartnotes_app/providers/notes_provider.dart';
import 'package:smartnotes_app/screens/conflict_screen.dart';
import 'package:smartnotes_app/screens/sync_status_screen.dart';
import 'package:smartnotes_app/widgets/sync_status_chip.dart';

Note _note(String id, {bool conflict = false}) => Note(
      id: id,
      title: 'Shopping',
      content: 'milk',
      type: NoteType.text,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      hasConflict: conflict,
    );

class _FakeNotes extends NotesProvider {
  SyncStatus status = SyncStatus.synced;
  SyncSummary summary = const SyncSummary();
  List<Note> attention = [];
  List<NoteConflict> conflicts = [];
  final resolved = <ConflictResolution>[];
  String? mergedContent;
  bool retried = false;
  int synced = 0;

  @override
  SyncStatus syncStatusOf(String noteId) => status;
  @override
  SyncSummary get syncSummary => summary;
  @override
  List<Note> get notesNeedingAttention => attention;
  @override
  List<Note> get notes => [_note('a', conflict: true)];
  @override
  Stream<List<NoteConflict>> watchOpenConflicts(String noteId) =>
      Stream.value(conflicts);
  @override
  Future<void> syncNow() async => synced++;
  @override
  Future<void> retryFailed() async => retried = true;
  @override
  Future<void> resolveConflict({
    required Note current,
    required NoteConflict conflict,
    required ConflictResolution resolution,
    String? mergedTitle,
    String? mergedContent,
    List<ChecklistItem>? mergedChecklist,
    int othersOpen = 0,
  }) async {
    resolved.add(resolution);
    this.mergedContent = mergedContent;
  }
}

Future<void> _show(WidgetTester tester, _FakeNotes notes, Widget child) async {
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider<NotesProvider>.value(
      value: notes,
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: child,
      ),
    ),
  );
  await tester.pump();
}

NoteConflict get _conflict => const NoteConflict(
      id: 'c1',
      noteId: 'a',
      baseRevision: 3,
      local: ConflictSide(
          title: 'Shopping', content: 'milk and eggs', deviceId: 'I', deviceName: 'iOS'),
      remote: ConflictSide(
          title: 'Shopping', content: 'milk and bread', deviceId: 'A', deviceName: 'Android'),
    );

void main() {
  group('status label', () {
    for (final entry in {
      SyncStatus.localSaved: 'Saved on device',
      SyncStatus.pending: 'Waiting to sync',
      SyncStatus.syncing: 'Syncing...',
      SyncStatus.synced: 'Synced',
      SyncStatus.failed: 'Sync failed',
      SyncStatus.conflict: 'Conflict detected',
    }.entries) {
      testWidgets('${entry.key.name} reads "${entry.value}"', (tester) async {
        final notes = _FakeNotes()..status = entry.key;
        await _show(tester, notes, const Scaffold(body: SyncStatusChip(noteId: 'a')));
        expect(find.text(entry.value), findsOneWidget);
      });
    }

    testWidgets('offline says it is waiting for the network', (tester) async {
      final notes = _FakeNotes()..status = SyncStatus.waitingForNetwork;
      await _show(tester, notes, const Scaffold(body: SyncStatusChip(noteId: 'a')));
      expect(find.text('Offline, waiting for network'), findsOneWidget);
    });

    testWidgets('the list badge is silent for notes that are fine', (tester) async {
      final notes = _FakeNotes()..status = SyncStatus.synced;
      await _show(tester, notes, const Scaffold(body: SyncBadge(noteId: 'a')));
      expect(find.byType(Icon), findsNothing);

      notes.status = SyncStatus.failed;
      await _show(tester, notes, const Scaffold(body: SyncBadge(noteId: 'a')));
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });
  });

  group('Sync Status screen', () {
    testWidgets('shows counts, last sync and lets the person sync and retry',
        (tester) async {
      final notes = _FakeNotes()
        ..summary = SyncSummary(
          pending: 2,
          failed: 1,
          conflicts: 0,
          isOnline: true,
          lastSyncedAt: DateTime(2026, 3, 4, 10, 30),
        )
        ..attention = [_note('b')];
      await _show(tester, notes, const SyncStatusScreen());

      expect(find.text('Sync Status'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('Waiting to sync'), findsWidgets);
      expect(find.textContaining('2026'), findsOneWidget);

      await tester.tap(find.text('Sync now'));
      await tester.pump();
      expect(notes.synced, 1);

      await tester.tap(find.text('Retry failed'));
      await tester.pump();
      expect(notes.retried, isTrue);
    });

    testWidgets('says everything is up to date when it is', (tester) async {
      await _show(tester, _FakeNotes(), const SyncStatusScreen());
      expect(find.text('All notes are up to date'), findsOneWidget);
    });
  });

  group('Conflict screen', () {
    testWidgets('shows both versions, their devices and the three choices',
        (tester) async {
      final notes = _FakeNotes()..conflicts = [_conflict];
      await _show(tester, notes, const ConflictScreen(noteId: 'a'));
      await tester.pump();
      expect(find.text('milk and eggs'), findsOneWidget);
      expect(find.text('milk and bread'), findsOneWidget);
      expect(find.textContaining('iOS'), findsOneWidget);
      expect(find.textContaining('Android'), findsOneWidget);
      expect(find.text('Keep My Version'), findsOneWidget);
      expect(find.text('Keep Other Version'), findsOneWidget);
      expect(find.text('Merge Both Versions'), findsOneWidget);
      expect(find.text('Review Later'), findsOneWidget);
    });

    testWidgets('Review Later leaves everything as it is', (tester) async {
      final notes = _FakeNotes()..conflicts = [_conflict];
      await _show(tester, notes, Builder(builder: (context) {
        return Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const ConflictScreen(noteId: 'a'))),
            child: const Text('open'),
          ),
        );
      }));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review Later'));
      await tester.pumpAndSettle();
      expect(notes.resolved, isEmpty);
      expect(find.text('Review Later'), findsNothing);
    });

    testWidgets('merging is never silent: it shows a draft to edit and waits',
        (tester) async {
      final notes = _FakeNotes()..conflicts = [_conflict];
      await _show(tester, notes, const ConflictScreen(noteId: 'a'));
      await tester.pump();
      await tester.tap(find.text('Merge Both Versions'));
      await tester.pump();
      expect(notes.resolved, isEmpty); // nothing happened yet
      expect(find.text('Save Merged Version'), findsOneWidget);
      // the draft holds both texts and can be edited
      final field = tester.widget<TextField>(find.byType(TextField).last);
      expect(field.controller!.text, contains('milk and bread'));
      expect(field.controller!.text, contains('milk and eggs'));
      await tester.enterText(find.byType(TextField).last, 'milk, eggs and bread');
      await tester.tap(find.text('Save Merged Version'));
      await tester.pumpAndSettle(const Duration(seconds: 5));
      expect(notes.resolved, [ConflictResolution.merged]);
      expect(notes.mergedContent, 'milk, eggs and bread');
    });

    testWidgets('cancelling the merge goes back to the choices', (tester) async {
      final notes = _FakeNotes()..conflicts = [_conflict];
      await _show(tester, notes, const ConflictScreen(noteId: 'a'));
      await tester.pump();
      await tester.tap(find.text('Merge Both Versions'));
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(find.text('Keep My Version'), findsOneWidget);
      expect(notes.resolved, isEmpty);
    });

    testWidgets('Keep Other Version resolves with the existing version when the late edit is this phone\'s',
        (tester) async {
      final notes = _FakeNotes()..conflicts = [_conflict];
      await _show(tester, notes, const ConflictScreen(noteId: 'a'));
      await tester.pump();
      // This test phone has no device id, so the late edit counts as "mine".
      await tester.tap(find.text('Keep Other Version'));
      await tester.pumpAndSettle(const Duration(seconds: 5));
      expect(notes.resolved, [ConflictResolution.keepCurrent]);
    });

    testWidgets('Keep My Version keeps the late edit', (tester) async {
      final notes = _FakeNotes()..conflicts = [_conflict];
      await _show(tester, notes, const ConflictScreen(noteId: 'a'));
      await tester.pump();
      await tester.tap(find.text('Keep My Version'));
      await tester.pumpAndSettle(const Duration(seconds: 5));
      expect(notes.resolved, [ConflictResolution.keepIncoming]);
    });
  });
}
