import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/services/widget_snapshot.dart';

Note note(
  String id, {
  String title = 'Title',
  NoteType type = NoteType.text,
  bool locked = false,
  required DateTime updated,
  String content = 'SECRET BODY',
}) {
  return Note(
    id: id,
    title: title,
    content: content,
    type: type,
    isLocked: locked,
    createdAt: DateTime(2026, 1, 1),
    updatedAt: updated,
  );
}

void main() {
  final t = DateTime(2026, 6, 1, 12);

  test('empty list gives an empty, signed-in snapshot', () {
    final s = buildWidgetSnapshot(const [], signedIn: true);
    expect(s.signedIn, isTrue);
    expect(s.notes, isEmpty);
  });

  test('signed-out snapshot carries no notes at all', () {
    final s = buildWidgetSnapshot([note('a', updated: t)], signedIn: false);
    expect(s.signedIn, isFalse);
    expect(s.notes, isEmpty);
  });

  test('keeps the three most recently edited notes, newest first', () {
    final s = buildWidgetSnapshot([
      note('old', updated: t),
      note('newest', updated: t.add(const Duration(hours: 3))),
      note('mid', updated: t.add(const Duration(hours: 1))),
      note('second', updated: t.add(const Duration(hours: 2))),
    ], signedIn: true);
    expect(s.notes.map((n) => n.id), ['newest', 'second', 'mid']);
  });

  test('a deleted note disappears once it leaves the list', () {
    final all = [
      note('a', updated: t),
      note('b', updated: t.add(const Duration(hours: 1))),
    ];
    final before = buildWidgetSnapshot(all, signedIn: true);
    final after = buildWidgetSnapshot(all.where((n) => n.id != 'b').toList(),
        signedIn: true);
    expect(before.notes.first.id, 'b');
    expect(after.notes.map((n) => n.id), ['a']);
  });

  test('locked notes keep their slot but hide the title', () {
    final s = buildWidgetSnapshot(
      [note('x', title: 'My bank PIN', locked: true, updated: t)],
      signedIn: true,
    );
    expect(s.notes.single.locked, isTrue);
    expect(s.notes.single.title, WidgetSnapshot.lockedTitle);
    expect(s.toJsonString().contains('bank'), isFalse);
  });

  test('note bodies are never included', () {
    final s = buildWidgetSnapshot([note('a', updated: t)], signedIn: true);
    expect(s.toJsonString().contains('SECRET BODY'), isFalse);
  });

  test('blank titles fall back to a readable label by type', () {
    final s = buildWidgetSnapshot([
      note('1', title: '   ', updated: t),
      note('2', title: '', type: NoteType.voice, updated: t),
      note('3', title: '', type: NoteType.checklist, updated: t),
    ], signedIn: true);
    expect(s.notes.map((n) => n.title).toSet(),
        {'Untitled note', 'Voice note', 'Checklist'});
  });

  test('long and multi-line titles are tidied and shortened', () {
    final s = buildWidgetSnapshot([
      note('a', title: 'line one\n\n  line two ${'x' * 100}', updated: t),
    ], signedIn: true);
    final title = s.notes.single.title;
    expect(title.contains('\n'), isFalse);
    expect(title.length, lessThanOrEqualTo(WidgetSnapshot.maxTitleLength));
    expect(title.endsWith('…'), isTrue);
  });

  test('JSON has the shape the native widgets read', () {
    final s = buildWidgetSnapshot([note('a', title: 'Hi', updated: t)],
        signedIn: true);
    final json = jsonDecode(s.toJsonString()) as Map<String, dynamic>;
    expect(json['v'], 1);
    expect(json['signedIn'], true);
    final first = (json['notes'] as List).single as Map<String, dynamic>;
    expect(first.keys.toSet(), {'id', 'title', 'type', 'locked', 'updatedAt'});
    expect(first['id'], 'a');
    expect(first['title'], 'Hi');
  });
}
