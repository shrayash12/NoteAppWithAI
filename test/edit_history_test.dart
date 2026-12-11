import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/utils/edit_history.dart';

void main() {
  final t0 = DateTime(2026, 1, 1, 12);
  DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

  group('EditHistory', () {
    test('starts with nothing to undo or redo', () {
      final h = EditHistory<String>('');
      expect(h.canUndo, isFalse);
      expect(h.canRedo, isFalse);
      expect(h.undo(), isNull);
      expect(h.redo(), isNull);
    });

    test('undo and redo walk back and forward', () {
      final h = EditHistory<String>('a');
      h.record('b');
      h.record('c');
      expect(h.undo(), 'b');
      expect(h.undo(), 'a');
      expect(h.canUndo, isFalse);
      expect(h.redo(), 'b');
      expect(h.redo(), 'c');
      expect(h.canRedo, isFalse);
    });

    test('a new edit clears redo', () {
      final h = EditHistory<String>('a');
      h.record('b');
      h.undo();
      expect(h.canRedo, isTrue);
      h.record('x');
      expect(h.canRedo, isFalse);
      expect(h.undo(), 'a');
    });

    test('typing in one group is a single step', () {
      final h = EditHistory<String>('');
      h.record('h', group: 'type', now: at(0));
      h.record('he', group: 'type', now: at(100));
      h.record('hel', group: 'type', now: at(200));
      expect(h.undo(), '');
      expect(h.canUndo, isFalse);
    });

    test('a pause or a different group starts a new step', () {
      final h = EditHistory<String>('');
      h.record('a', group: 'type', now: at(0));
      h.record('ab', group: 'type', now: at(5000)); // too long a pause
      h.record('a', group: 'delete', now: at(5100));
      expect(h.undo(), 'ab');
      expect(h.undo(), 'a');
      expect(h.undo(), '');
    });

    test('ending a group (a space) splits words', () {
      final h = EditHistory<String>('');
      h.record('hi', group: 'type', now: at(0));
      h.record('hi ', group: 'type', endGroup: true, now: at(100));
      h.record('hi t', group: 'type', now: at(200));
      expect(h.undo(), 'hi ');
      expect(h.undo(), '');
    });

    test('a change with no group (paste) is its own step', () {
      final h = EditHistory<String>('');
      h.record('a', group: 'type', now: at(0));
      h.record('abcdef', now: at(10));
      h.record('abcdefg', group: 'type', now: at(20));
      expect(h.undo(), 'abcdef');
      expect(h.undo(), 'a');
    });

    test('an unchanged state adds no step', () {
      final h = EditHistory<String>('a');
      h.record('a');
      expect(h.canUndo, isFalse);
    });

    test('comparison can ignore details such as the cursor', () {
      final h = EditHistory<(String, int)>(('a', 0), same: (x, y) => x.$1 == y.$1);
      h.record(('a', 1)); // cursor moved only
      expect(h.canUndo, isFalse);
      expect(h.current.$2, 1);
    });

    test('keeps only the most recent steps', () {
      final h = EditHistory<int>(0, limit: 3);
      for (var i = 1; i <= 10; i++) {
        h.record(i);
      }
      var steps = 0;
      while (h.undo() != null) {
        steps++;
      }
      expect(steps, 3);
    });
  });

  group('classifyTextEdit', () {
    test('one typed letter groups; a space ends the group', () {
      expect(classifyTextEdit('ab', 'abc').group, 'type');
      expect(classifyTextEdit('ab', 'abc').endGroup, isFalse);
      expect(classifyTextEdit('ab', 'ab ').endGroup, isTrue);
    });
    test('one deleted letter groups', () {
      expect(classifyTextEdit('abc', 'ab').group, 'delete');
    });
    test('paste, cut and replace are separate steps', () {
      expect(classifyTextEdit('ab', 'abcdef').group, isNull);
      expect(classifyTextEdit('abcdef', 'ab').group, isNull);
      expect(classifyTextEdit('abc', 'axc').group, isNull); // replaced a letter
    });
    test('works in the middle of the text', () {
      expect(classifyTextEdit('ac', 'abc').group, 'type');
    });
  });

  group('cursorAfterChange', () {
    test('goes to the end of what changed', () {
      expect(cursorAfterChange('hello', 'hello world'), 11);
      expect(cursorAfterChange('hello world', 'hello'), 5);
      expect(cursorAfterChange('ac', 'abc'), 2);
      expect(cursorAfterChange('abc', 'ac'), 1);
    });
  });
}
