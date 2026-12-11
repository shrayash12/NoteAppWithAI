import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/models/note_version.dart';
import 'package:smartnotes_app/utils/retention_policy.dart';
import 'package:smartnotes_app/utils/version_recorder.dart';

Note _note({DateTime? deletedAt, String? voicePath, String? imagePath}) => Note(
      id: 'n',
      title: 't',
      type: NoteType.text,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      deletedAt: deletedAt,
      voicePath: voicePath,
      imagePath: imagePath,
    );

NoteVersion _version(String id, DateTime at) => NoteVersion(
      id: id,
      noteId: 'n',
      title: 't',
      content: id,
      createdAt: at,
    );

void main() {
  final now = DateTime(2026, 6, 30, 12);

  group('trash expiry', () {
    test('a note deleted 29 days ago stays', () {
      expect(isTrashExpired(_note(deletedAt: now.subtract(const Duration(days: 29, hours: 23))), now), isFalse);
    });
    test('a note deleted 30 days ago expires', () {
      expect(isTrashExpired(_note(deletedAt: now.subtract(const Duration(days: 30))), now), isTrue);
    });
    test('a note that is not deleted never expires', () {
      expect(isTrashExpired(_note(), now), isFalse);
    });
  });

  group('versionsToPrune', () {
    test('keeps the 30 newest', () {
      final versions = [
        for (var i = 0; i < 35; i++) _version('v$i', now.subtract(Duration(hours: i))),
      ];
      final prune = versionsToPrune(versions, now, VersionPolicy.standard);
      expect(prune.length, 5);
      expect(prune.map((v) => v.id).toSet(), {'v30', 'v31', 'v32', 'v33', 'v34'});
    });

    test('removes versions older than 90 days but always keeps the newest', () {
      final versions = [
        _version('old1', now.subtract(const Duration(days: 200))),
        _version('old2', now.subtract(const Duration(days: 100))),
        _version('new', now.subtract(const Duration(days: 1))),
      ];
      expect(versionsToPrune(versions, now, VersionPolicy.standard).map((v) => v.id),
          unorderedEquals(['old1', 'old2']));

      final onlyOld = [_version('a', now.subtract(const Duration(days: 300)))];
      expect(versionsToPrune(onlyOld, now, VersionPolicy.standard), isEmpty);
    });

    test('limits can be changed', () {
      final versions = [for (var i = 0; i < 5; i++) _version('v$i', now.subtract(Duration(hours: i)))];
      const policy = VersionPolicy(maxVersions: 2);
      expect(versionsToPrune(versions, now, policy).length, 3);
    });
  });

  group('unsharedFiles', () {
    String nameOf(String p) => p.split('/').last;
    test('files used by another note are not removed', () {
      final removed = [_note(voicePath: '/a/one.m4a', imagePath: '/a/pic.jpg')];
      final remaining = [_note(imagePath: '/b/pic.jpg')];
      expect(unsharedFiles(removed, remaining, nameOf), {'/a/one.m4a'});
    });
  });

  group('VersionRecorder', () {
    late List<String> saved;
    late DateTime clock;
    VersionRecorder make(Note? original) => VersionRecorder(
          original: original,
          capture: (n, reason) async => saved.add('$reason:${n.title}'),
          clock: () => clock,
        );
    setUp(() {
      saved = [];
      clock = DateTime(2026, 1, 1, 9);
    });

    test('saves the original once, on the first change', () {
      final r = make(_note());
      r.noteChanged(() => _note());
      r.noteChanged(() => _note());
      expect(saved, ['before_edit:t']);
    });

    test('a new note has no original to save', () {
      final r = make(null);
      r.noteChanged(() => _note());
      expect(saved, isEmpty);
    });

    test('saves again after 5 minutes of editing, not before', () {
      final r = make(_note());
      r.noteChanged(() => _note());
      clock = clock.add(const Duration(minutes: 4));
      r.noteChanged(() => _note());
      expect(saved.length, 1);
      clock = clock.add(const Duration(minutes: 1, seconds: 1));
      r.noteChanged(() => _note());
      expect(saved, ['before_edit:t', 'periodic:t']);
    });

    test('saves when closed only if something changed', () {
      final untouched = make(_note());
      untouched.finish(_note());
      expect(saved, isEmpty);

      final edited = make(_note());
      edited.noteChanged(() => _note());
      edited.finish(_note());
      expect(saved.last, 'exit:t');
    });

    test('manual save', () {
      make(_note()).saveNow(_note());
      expect(saved, ['manual:t']);
    });
  });
}
