import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:smartnotes_app/l10n/app_localizations.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/models/note_version.dart';
import 'package:smartnotes_app/providers/notes_provider.dart';
import 'package:smartnotes_app/screens/checklist_screen.dart';
import 'package:smartnotes_app/screens/text_note_screen.dart';

/// Records writes instead of touching the phone or the cloud.
class _FakeNotes extends NotesProvider {
  final added = <Note>[];
  final updated = <Note>[];
  final versions = <String>[]; // "reason:title/content"

  @override
  Future<void> addNote(Note note) async => added.add(note);

  @override
  Future<void> updateNote(Note note) async => updated.add(note);

  @override
  Future<NoteVersion?> captureVersion(Note note,
      {String reason = VersionReason.periodic, String? deviceName}) async {
    versions.add('$reason:${note.title}/${note.content}');
    return null;
  }
}

Note _saved({String title = 'Title', String content = 'Body'}) => Note(
      id: 'n1',
      title: title,
      content: content,
      type: NoteType.text,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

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

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

Finder get _undoButton => find.widgetWithIcon(IconButton, Icons.undo);
Finder get _redoButton => find.widgetWithIcon(IconButton, Icons.redo);
bool _enabled(WidgetTester tester, Finder f) =>
    tester.widget<IconButton>(f).onPressed != null;

Finder get _content => find.byType(TextField).at(1);
String _text(WidgetTester tester, Finder f) =>
    tester.widget<TextField>(f).controller!.text;

void main() {
  group('text note undo / redo', () {
    testWidgets('both buttons start disabled', (tester) async {
      await _open(tester, showTextNoteModal);
      expect(_enabled(tester, _undoButton), isFalse);
      expect(_enabled(tester, _redoButton), isFalse);
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });

    testWidgets('undo and redo a paste', (tester) async {
      await _open(tester, showTextNoteModal);
      await tester.enterText(_content, 'pasted text');
      await tester.pump();
      expect(_enabled(tester, _undoButton), isTrue);
      expect(_enabled(tester, _redoButton), isFalse);

      await tester.tap(_undoButton);
      await tester.pump();
      expect(_text(tester, _content), '');
      expect(_enabled(tester, _undoButton), isFalse);
      expect(_enabled(tester, _redoButton), isTrue);

      await tester.tap(_redoButton);
      await tester.pump();
      expect(_text(tester, _content), 'pasted text');
      expect(_enabled(tester, _redoButton), isFalse);
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });

    testWidgets('typing letter by letter undoes in one step', (tester) async {
      await _open(tester, showTextNoteModal);
      for (final text in ['h', 'he', 'hel', 'hell', 'hello']) {
        await tester.enterText(_content, text);
      }
      await tester.pump();
      await tester.tap(_undoButton);
      await tester.pump();
      expect(_text(tester, _content), '');
      expect(_enabled(tester, _undoButton), isFalse);
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });

    testWidgets('a space ends the step, so undo goes one word at a time',
        (tester) async {
      await _open(tester, showTextNoteModal);
      for (final text in ['a', 'ab', 'ab ', 'ab c', 'ab cd']) {
        await tester.enterText(_content, text);
      }
      await tester.pump();
      await tester.tap(_undoButton);
      await tester.pump();
      expect(_text(tester, _content), 'ab ');
      await tester.tap(_undoButton);
      await tester.pump();
      expect(_text(tester, _content), '');
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });

    testWidgets('a new edit after undo clears redo', (tester) async {
      await _open(tester, showTextNoteModal);
      await tester.enterText(_content, 'first paste');
      await tester.pump();
      await tester.tap(_undoButton);
      await tester.pump();
      expect(_enabled(tester, _redoButton), isTrue);
      await tester.enterText(_content, 'something else');
      await tester.pump();
      expect(_enabled(tester, _redoButton), isFalse);
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });

    testWidgets('undo puts the cursor where the text changed', (tester) async {
      await _open(tester, showTextNoteModal);
      await tester.enterText(_content, 'hello world');
      await tester.pump();
      await tester.enterText(_content, 'hello big world');
      await tester.pump();
      await tester.tap(_undoButton);
      await tester.pump();
      final controller = tester.widget<TextField>(_content).controller!;
      expect(controller.text, 'hello world');
      expect(controller.selection.baseOffset, 6);
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });

    testWidgets('undo is saved like any other edit', (tester) async {
      final notes = await _open(
          tester, (c) => showTextNoteModal(c, note: _saved(content: 'Body')));
      await tester.enterText(_content, 'Body and more');
      await tester.pump(const Duration(seconds: 1));
      expect(notes.updated.last.content, 'Body and more');
      await tester.tap(_undoButton);
      await tester.pump(const Duration(seconds: 1));
      expect(notes.updated.last.content, 'Body');
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });

    testWidgets('undo and redo work without any network', (tester) async {
      // The fake provider has no cloud and no phone storage; undo is local.
      await _open(tester, showTextNoteModal);
      await tester.enterText(_content, 'offline');
      await tester.pump();
      await tester.tap(_undoButton);
      await tester.pump();
      expect(_text(tester, _content), '');
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });
  });

  group('checklist undo / redo', () {
    testWidgets('adding and removing items can be undone', (tester) async {
      await _open(tester, showChecklistModal);
      expect(_enabled(tester, _undoButton), isFalse);

      await tester.enterText(find.byType(TextField).at(1), 'bread');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.text('bread'), findsOneWidget);
      expect(_enabled(tester, _undoButton), isTrue);

      await tester.tap(_undoButton);
      await tester.pump();
      expect(find.text('bread'), findsNothing);
      expect(_enabled(tester, _redoButton), isTrue);

      await tester.tap(_redoButton);
      await tester.pump();
      expect(find.text('bread'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });

    testWidgets('checking an item can be undone', (tester) async {
      await _open(tester, showChecklistModal);
      await tester.enterText(find.byType(TextField).at(1), 'milk');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      await tester.tap(_undoButton);
      await tester.pump();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
      await tester.tap(_redoButton);
      await tester.pump();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });
  });

  group('checklist delete', () {
    testWidgets('deleting an item can be undone', (tester) async {
      await _open(tester, showChecklistModal);
      await tester.enterText(find.byType(TextField).at(1), 'eggs');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      // The row's own close button, not the editor's.
      await tester.tap(find
          .descendant(of: find.byType(Dialog), matching: find.byIcon(Icons.close))
          .last);
      await tester.pump();
      expect(find.text('eggs'), findsNothing);
      await tester.tap(_undoButton);
      await tester.pump();
      expect(find.text('eggs'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });
  });

  group('versions from the editor', () {
    testWidgets('editing an existing note saves the original, then the result when closed',
        (tester) async {
      final notes = await _open(
          tester, (c) => showTextNoteModal(c, note: _saved(content: 'before')));
      await tester.enterText(_content, 'after');
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Done'));
      await _settle(tester);
      expect(notes.versions, [
        '${VersionReason.beforeEdit}:Title/before',
        '${VersionReason.exit}:Title/after',
      ]);
    });

    testWidgets('opening a note and closing it without changes saves no version',
        (tester) async {
      final notes =
          await _open(tester, (c) => showTextNoteModal(c, note: _saved()));
      await tester.tap(find.text('Done'));
      await _settle(tester);
      expect(notes.versions, isEmpty);
    });

    testWidgets('"Save Version Now" saves a version', (tester) async {
      final notes =
          await _open(tester, (c) => showTextNoteModal(c, note: _saved()));
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Version Now'));
      await tester.pumpAndSettle();
      expect(notes.versions, ['${VersionReason.manual}:Title/Body']);
      await tester.tap(find.text('Done'));
      await _settle(tester);
    });
  });
}
