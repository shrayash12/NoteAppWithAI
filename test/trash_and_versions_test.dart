import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/models/note_version.dart';
import 'package:smartnotes_app/providers/notes_provider.dart';
import 'package:smartnotes_app/utils/retention_policy.dart';

Note _note(String id, {String title = 'Title', String content = 'Body'}) {
  final date = DateTime(2026, 1, 1);
  return Note(
    id: id,
    title: title,
    content: content,
    type: NoteType.text,
    createdAt: date,
    updatedAt: date,
  );
}

/// A provider in guest mode, where everything lives on the phone.
Future<NotesProvider> _guest({VersionPolicy? policy}) async {
  final provider = NotesProvider(versionPolicy: policy ?? VersionPolicy.standard);
  await provider.enableGuestMode();
  return provider;
}

/// A new provider reading what the previous one saved, as after an app restart.
Future<NotesProvider> _restart() async {
  final provider = NotesProvider();
  await provider.enableGuestMode();
  return provider;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Daily reminders need the phone's notification system, so turn them off.
  setUp(() => SharedPreferences.setMockInitialValues({'notifications': false}));

  group('Trash', () {
    test('delete moves a note to Recently Deleted and keeps everything', () async {
      final p = await _guest();
      await p.addNote(_note('a', content: 'keep me').copyWith(isPinned: true, folderId: 'work'));
      await p.deleteNote('a');

      expect(p.notes, isEmpty);
      expect(p.trash.length, 1);
      final kept = p.trash.single;
      expect(kept.content, 'keep me');
      expect(kept.isPinned, isTrue);
      expect(kept.folderId, 'work');
      expect(kept.deletedAt, isNotNull);
    });

    test('a deleted note is hidden from every list', () async {
      final p = await _guest();
      await p.addNote(_note('a'));
      await p.addNote(_note('b'));
      await p.deleteNote('a');
      expect(p.allNotes.map((n) => n.id), ['b']);
      expect(p.applyFilters(p.allNotes).map((n) => n.id), ['b']);
    });

    test('restore puts it back with its content', () async {
      final p = await _guest();
      await p.addNote(_note('a', content: 'hello').copyWith(folderId: 'ideas'));
      await p.deleteNote('a');
      await p.restoreFromTrash('a');

      expect(p.trash, isEmpty);
      final back = p.notes.single;
      expect(back.id, 'a');
      expect(back.content, 'hello');
      expect(back.folderId, 'ideas');
      expect(back.deletedAt, isNull);
    });

    test('permanent delete removes the note and its versions', () async {
      final p = await _guest();
      await p.addNote(_note('a'));
      await p.captureVersion(_note('a'), reason: VersionReason.manual);
      await p.deleteNote('a');
      await p.deletePermanently('a');

      expect(p.trash, isEmpty);
      expect(await p.watchVersions('a').first, isEmpty);
      final again = await _restart();
      expect(again.trash, isEmpty);
      expect(again.notes, isEmpty);
      expect(await again.watchVersions('a').first, isEmpty);
    });

    test('permanent delete only works on notes in Recently Deleted', () async {
      final p = await _guest();
      await p.addNote(_note('a'));
      await p.deletePermanently('a');
      expect(p.notes.length, 1);
    });

    test('empty trash removes everything in it and nothing else', () async {
      final p = await _guest();
      for (final id in ['a', 'b', 'c']) {
        await p.addNote(_note(id));
      }
      await p.deleteNote('a');
      await p.deleteNote('b');
      await p.emptyTrash();
      expect(p.trash, isEmpty);
      expect(p.notes.map((n) => n.id), ['c']);
    });

    test('discard removes a draft without using Trash', () async {
      final p = await _guest();
      await p.addNote(_note('a'));
      await p.discardNote('a');
      expect(p.notes, isEmpty);
      expect(p.trash, isEmpty);
    });

    test('notes in Trash survive an app restart', () async {
      final p = await _guest();
      await p.addNote(_note('a', content: 'x'));
      await p.addNote(_note('b'));
      await p.deleteNote('a');

      final again = await _restart();
      expect(again.notes.map((n) => n.id), ['b']);
      expect(again.trash.single.id, 'a');
      expect(again.trash.single.content, 'x');
    });

    test('editing a note never changes whether it is deleted', () async {
      final p = await _guest();
      await p.addNote(_note('a'));
      await p.deleteNote('a');
      // An editor that was open on an old copy saves late.
      await p.updateNote(_note('a', content: 'late'));
      expect(p.notes, isEmpty);
      expect(p.trash.single.deletedAt, isNotNull);
    });

    test('30 days later the note is removed, 29 days later it is not', () async {
      final p = await _guest();
      await p.addNote(_note('a'));
      await p.deleteNote('a');
      final deletedAt = p.trash.single.deletedAt!;

      expect(await p.purgeExpired(now: deletedAt.add(const Duration(days: 29, hours: 23))), 0);
      expect(p.trash.length, 1);

      expect(await p.purgeExpired(now: deletedAt.add(const Duration(days: 30))), 1);
      expect(p.trash, isEmpty);
    });

    test('expired notes are cleaned up when the app next starts', () async {
      final old = _note('old').copyWith(
          deletedAt: DateTime.now().subtract(const Duration(days: 45)));
      final recent = _note('recent').copyWith(
          deletedAt: DateTime.now().subtract(const Duration(days: 3)));
      SharedPreferences.setMockInitialValues({
        'notifications': false,
        'guest_notes': NotesJson.encode([old, recent]),
      });
      final p = await _restart();
      expect(p.trash.map((n) => n.id), ['recent']);
    });

    test('the newest deletion is listed first', () async {
      final p = await _guest();
      await p.addNote(_note('a'));
      await p.addNote(_note('b'));
      await p.deleteNote('a');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await p.deleteNote('b');
      expect(p.trash.map((n) => n.id), ['b', 'a']);
    });
  });

  group('Revision', () {
    test('goes up when the text changes, not when only a flag changes', () async {
      final p = await _guest();
      await p.addNote(_note('a'));
      await p.updateNote(_note('a', content: 'changed'));
      expect(p.notes.single.revision, 1);
      await p.updateNote(_note('a', content: 'changed').copyWith(isFavorite: true));
      expect(p.notes.single.revision, 1);
      await p.updateNote(_note('a', content: 'changed again'));
      expect(p.notes.single.revision, 2);
    });
  });

  group('Versions', () {
    test('a version keeps the title and text at that moment', () async {
      final p = await _guest();
      final v = await p.captureVersion(_note('a', title: 'T1', content: 'one'));
      expect(v, isNotNull);
      final list = await p.watchVersions('a').first;
      expect(list.single.title, 'T1');
      expect(list.single.content, 'one');
    });

    test('the same content is not saved twice', () async {
      final p = await _guest();
      expect(await p.captureVersion(_note('a')), isNotNull);
      expect(await p.captureVersion(_note('a')), isNull);
      expect((await p.watchVersions('a').first).length, 1);
    });

    test('changed content makes a new version, newest first', () async {
      final p = await _guest();
      await p.captureVersion(_note('a', content: 'one'));
      await p.captureVersion(_note('a', content: 'two'));
      final list = await p.watchVersions('a').first;
      expect(list.map((v) => v.content), ['two', 'one']);
    });

    test('an empty note is not saved', () async {
      final p = await _guest();
      expect(await p.captureVersion(_note('a', title: '', content: '')), isNull);
    });

    test('versions of one note do not appear in another', () async {
      final p = await _guest();
      await p.captureVersion(_note('a', content: 'for a'));
      expect(await p.watchVersions('b').first, isEmpty);
    });

    test('only the newest 30 are kept', () async {
      final p = await _guest();
      for (var i = 0; i < 35; i++) {
        await p.captureVersion(_note('a', content: 'v$i'));
      }
      final list = await p.watchVersions('a').first;
      expect(list.length, 30);
      expect(list.first.content, 'v34');
      expect(list.last.content, 'v5');
    });

    test('limits can be configured', () async {
      final p = await _guest(policy: const VersionPolicy(maxVersions: 3));
      for (var i = 0; i < 6; i++) {
        await p.captureVersion(_note('a', content: 'v$i'));
      }
      expect((await p.watchVersions('a').first).length, 3);
    });

    test('versions survive an app restart', () async {
      final p = await _guest();
      await p.captureVersion(_note('a', content: 'kept'));
      final again = await _restart();
      expect((await again.watchVersions('a').first).single.content, 'kept');
    });

    test('restore: saves the current text first, then brings back the old text', () async {
      final p = await _guest();
      await p.addNote(_note('a', content: 'old'));
      await p.captureVersion(_note('a', content: 'old'), reason: VersionReason.manual);
      await p.updateNote(_note('a', content: 'new'));

      final old = (await p.watchVersions('a').first).single;
      final current = p.notes.single;
      final restored = await p.restoreVersion(current, old);

      expect(restored!.content, 'old');
      expect(p.notes.single.content, 'old');

      final list = await p.watchVersions('a').first;
      expect(list.map((v) => v.content), containsAll(['old', 'new']));
      expect(list.any((v) => v.reason == VersionReason.beforeRestore && v.content == 'new'), isTrue);
    });

    test('restore keeps the note\'s folder, pin and other settings', () async {
      final p = await _guest();
      await p.addNote(_note('a', content: 'old').copyWith(folderId: 'work', isPinned: true));
      await p.captureVersion(p.notes.single);
      await p.updateNote(p.notes.single.copyWith(content: 'new', folderId: 'ideas'));
      final version = (await p.watchVersions('a').first).single;
      await p.restoreVersion(p.notes.single, version);
      expect(p.notes.single.folderId, 'ideas'); // the version is text only
      expect(p.notes.single.isPinned, isTrue);
    });

    test('restore moves the modified time forward and bumps the revision', () async {
      final p = await _guest();
      await p.addNote(_note('a', content: 'old'));
      await p.captureVersion(_note('a', content: 'old'));
      await p.updateNote(_note('a', content: 'new'));
      final before = p.notes.single;
      final version = (await p.watchVersions('a').first).single;
      await p.restoreVersion(before, version);
      expect(p.notes.single.updatedAt.isAfter(before.updatedAt) ||
          p.notes.single.updatedAt == before.updatedAt, isTrue);
      expect(p.notes.single.revision, before.revision + 1);
    });

    test('restoring twice in a row does not pile up duplicates', () async {
      final p = await _guest();
      await p.addNote(_note('a', content: 'old'));
      await p.captureVersion(_note('a', content: 'old'));
      await p.updateNote(_note('a', content: 'new'));
      final version = (await p.watchVersions('a').first).last;
      await p.restoreVersion(p.notes.single, version);
      final count = (await p.watchVersions('a').first).length;
      await p.restoreVersion(p.notes.single, version);
      expect((await p.watchVersions('a').first).length, count);
    });

    test('watchVersions updates as versions are added', () async {
      final p = await _guest();
      final seen = <int>[];
      final sub = p.watchVersions('a').listen((l) => seen.add(l.length));
      await Future<void>.delayed(Duration.zero);
      await p.captureVersion(_note('a', content: 'one'));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(seen, [0, 1]);
    });
  });

  group('Guest notes become account notes', () {
    test('trash and versions are saved in the right format', () {
      final note = _note('a').copyWith(deletedAt: DateTime(2026, 2, 1), revision: 4);
      final json = note.toJson();
      expect(Note.fromJson(json).deletedAt, DateTime(2026, 2, 1));
      expect(Note.fromJson(json).revision, 4);
      // Old saved notes have neither field.
      json.remove('deletedAt');
      json.remove('revision');
      expect(Note.fromJson(json).deletedAt, isNull);
      expect(Note.fromJson(json).revision, 0);
    });

    test('a note that reaches the cloud can only be undeleted on purpose', () {
      final deleted = _note('a').copyWith(deletedAt: DateTime(2026, 2, 1));
      // Ordinary updates never contain the delete marker or the revision.
      expect(deleted.toFirestore().containsKey('deletedAt'), isFalse);
      expect(deleted.toFirestore().containsKey('revision'), isFalse);
      // Only creating a note writes them.
      expect(deleted.toFirestoreForCreate().containsKey('deletedAt'), isTrue);
    });
  });
}

/// The format guest notes are saved in.
class NotesJson {
  static String encode(List<Note> notes) =>
      jsonEncode(notes.map((n) => n.toJson()).toList());
}
