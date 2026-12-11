import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:smartnotes_app/l10n/app_localizations.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/providers/notes_provider.dart';
import 'package:smartnotes_app/screens/checklist_screen.dart';
import 'package:smartnotes_app/screens/text_note_screen.dart';

/// Records writes instead of touching the phone or the cloud.
class _FakeNotes extends NotesProvider {
  final added = <Note>[];
  final updated = <Note>[];

  @override
  Future<void> addNote(Note note) async => added.add(note);

  @override
  Future<void> updateNote(Note note) async => updated.add(note);
}

Future<_FakeNotes> _open(
  WidgetTester tester,
  void Function(BuildContext) show,
) async {
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);

  final notes = _FakeNotes();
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
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => show(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return notes;
}

/// Lets the "saved" banner finish so no timer is left running.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a text note is saved while typing, without a Save button',
      (tester) async {
    final notes = await _open(tester, showTextNoteModal);
    expect(find.text('Save Note'), findsNothing);

    await tester.enterText(find.byType(TextField).at(1), 'milk');
    await tester.pump(const Duration(seconds: 1));
    expect(notes.added.single.content, 'milk');

    await tester.enterText(find.byType(TextField).at(1), 'milk and eggs');
    await tester.tap(find.text('Done'));
    await _settle(tester);
    expect(notes.added, hasLength(1));
    expect(notes.updated.single.content, 'milk and eggs');
    expect(notes.updated.single.id, notes.added.single.id);
  });

  testWidgets('closing straight after typing still saves', (tester) async {
    final notes = await _open(tester, showTextNoteModal);
    await tester.enterText(find.byType(TextField).first, 'quick');
    await tester.tap(find.byIcon(Icons.close).first);
    await _settle(tester);
    expect(notes.added.single.title, 'quick');
  });

  testWidgets('an empty new note is not saved', (tester) async {
    final notes = await _open(tester, showTextNoteModal);
    await tester.tap(find.text('Done'));
    await _settle(tester);
    expect(notes.added, isEmpty);
    expect(notes.updated, isEmpty);
  });

  testWidgets('a checklist keeps an item that was typed but not added',
      (tester) async {
    final notes = await _open(tester, showChecklistModal);
    await tester.enterText(find.byType(TextField).at(1), 'bread');
    await tester.tap(find.text('Done'));
    await _settle(tester);
    expect(notes.added.single.checklistItems!.single.text, 'bread');
  });
}
