import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/providers/notes_provider.dart';

Note _note(
  String id, {
  NoteType type = NoteType.text,
  int day = 1,
  String? title,
  bool pinned = false,
  bool favorite = false,
  bool locked = false,
}) {
  final date = DateTime(2026, 1, day);
  return Note(
    id: id,
    title: title ?? id,
    type: type,
    createdAt: date,
    updatedAt: date,
    isPinned: pinned,
    isFavorite: favorite,
    isLocked: locked,
  );
}

List<String> _ids(List<Note> notes) => notes.map((n) => n.id).toList();

void main() {
  group('NoteFilter.apply', () {
    final notes = [
      _note('text1', day: 1),
      _note('voice1', type: NoteType.voice, day: 2, favorite: true),
      _note('photo1', type: NoteType.photo, day: 3, locked: true),
      _note('text2', day: 4, pinned: true),
      _note('list1', type: NoteType.checklist, day: 5, favorite: true),
    ];

    test('no filter keeps every note, pinned first, newest next', () {
      expect(
        _ids(NoteFilter.none.apply(notes)),
        ['text2', 'list1', 'photo1', 'voice1', 'text1'],
      );
    });

    test('note type keeps only the chosen types', () {
      const filter =
          NoteFilter(noteTypes: {NoteType.voice, NoteType.checklist});
      expect(_ids(filter.apply(notes)), ['list1', 'voice1']);
    });

    test('pinned, favorites and locked each filter', () {
      expect(_ids(const NoteFilter(isPinned: true).apply(notes)), ['text2']);
      expect(
        _ids(const NoteFilter(isFavorite: true).apply(notes)),
        ['list1', 'voice1'],
      );
      expect(_ids(const NoteFilter(isLocked: true).apply(notes)), ['photo1']);
    });

    test('type and status filters combine', () {
      const filter = NoteFilter(noteTypes: {NoteType.voice}, isFavorite: true);
      expect(_ids(filter.apply(notes)), ['voice1']);
    });

    test('oldest and A-Z sorting, pinned still first', () {
      expect(
        _ids(const NoteFilter(sortOrder: SortOrder.oldest).apply(notes)),
        ['text2', 'text1', 'voice1', 'photo1', 'list1'],
      );
      final titled = [
        _note('b', title: 'banana'),
        _note('a', title: 'Apple'),
        _note('c', title: 'cherry', pinned: true),
      ];
      expect(
        _ids(const NoteFilter(sortOrder: SortOrder.alphabetical).apply(titled)),
        ['c', 'a', 'b'],
      );
    });

    test('does not change the list it was given', () {
      final copy = notes.toList();
      const NoteFilter(isLocked: true).apply(notes);
      expect(_ids(notes), _ids(copy));
    });

    test('hasActiveFilters ignores the sort order', () {
      expect(const NoteFilter(sortOrder: SortOrder.oldest).hasActiveFilters,
          isFalse);
      expect(const NoteFilter(isLocked: true).hasActiveFilters, isTrue);
    });
  });

  group('reorderedByVisible', () {
    // Stored order a, b, c, d; c is pinned so the screen shows c, a, b, d.
    final all = [_note('a'), _note('b'), _note('c', pinned: true), _note('d')];
    final shown = [all[2], all[0], all[1], all[3]];

    test('moves the note the user dragged, not the one at that stored index',
        () {
      // Drag "a" (row 1 on screen) to the bottom.
      expect(_ids(reorderedByVisible(all, shown, 1, 4)), ['c', 'b', 'd', 'a']);
    });

    test('moving up uses the target row as given', () {
      // Drag "d" (row 3) up to row 1.
      expect(_ids(reorderedByVisible(all, shown, 3, 1)), ['c', 'd', 'a', 'b']);
    });

    test('notes not on screen keep their order at the end', () {
      final extra = [...all, _note('e')];
      expect(
        _ids(reorderedByVisible(extra, shown, 0, 0)),
        ['c', 'a', 'b', 'd', 'e'],
      );
    });

    test('an out-of-range drag changes nothing', () {
      expect(_ids(reorderedByVisible(all, shown, 9, 0)), _ids(all));
    });
  });
}
