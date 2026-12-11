import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/providers/notes_provider.dart';
import 'package:smartnotes_app/services/attachment_sync_service.dart';
import 'package:smartnotes_app/utils/local_files.dart';
import 'package:smartnotes_app/utils/note_autosaver.dart';

Note _note(
  String id, {
  NoteType type = NoteType.voice,
  String title = 'title',
  String? voicePath,
  String? imagePath,
  String? originalImagePath,
  String? pdfPath,
}) {
  final date = DateTime(2026, 1, 1);
  return Note(
    id: id,
    title: title,
    type: type,
    createdAt: date,
    updatedAt: date,
    voicePath: voicePath,
    imagePath: imagePath,
    originalImagePath: originalImagePath,
    pdfPath: pdfPath,
  );
}

String _link(String folder, String name) =>
    'https://firebasestorage.googleapis.com/v0/b/app/o/$folder%2F$name?alt=media&token=t';

void main() {
  group('LocalFiles', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('notes');
      LocalFiles.directory = dir.path;
    });

    tearDown(() {
      LocalFiles.directory = null;
      dir.deleteSync(recursive: true);
    });

    test('opens the phone copy of an uploaded file', () {
      File('${dir.path}/a.m4a').writeAsStringSync('x');
      expect(LocalFiles.resolve(_link('voice_notes', 'a.m4a')),
          '${dir.path}/a.m4a');
    });

    test('keeps the link when there is no phone copy', () {
      final link = _link('photos', 'b.jpg');
      expect(LocalFiles.resolve(link), link);
    });

    test('finds a file after iOS has moved the app folder', () {
      File('${dir.path}/c.png').writeAsStringSync('x');
      expect(LocalFiles.resolve('/old/folder/c.png'), '${dir.path}/c.png');
    });
  });

  group('pendingUploads', () {
    List<PendingUpload> pending(List<Note> notes) => pendingUploads(
          notes,
          resolve: (p) => p,
          exists: (p) => p.startsWith('/here/'),
        );

    test('lists phone files and skips uploaded ones and other phones', () {
      final result = pending([
        _note('1', voicePath: '/here/a.m4a'),
        _note('2', voicePath: _link('voice_notes', 'b.m4a')),
        _note('3', voicePath: '/another-phone/c.m4a'),
      ]);
      expect(result.map((u) => u.noteId), ['1']);
      expect(result.single.storagePath, 'voice_notes/a.m4a');
      expect(result.single.contentType, 'audio/mp4');
    });

    test('uploads a file used twice only once', () {
      final result = pending([
        _note('1',
            type: NoteType.document,
            imagePath: '/here/page.jpg',
            originalImagePath: '/here/page.jpg',
            pdfPath: '/here/doc.pdf'),
      ]);
      expect(result.map((u) => u.storagePath),
          ['photos/page.jpg', 'pdfs/doc.pdf']);
      expect(result.first.fields, ['imagePath', 'originalImagePath']);
    });

    test('drawings keep their own folder', () {
      final result = pending(
          [_note('1', type: NoteType.drawing, imagePath: '/here/d.png')]);
      expect(result.single.storagePath, 'drawings/d.png');
    });
  });

  group('AttachmentSyncService', () {
    test('a failed upload stays pending and is retried', () async {
      var note = _note('1', voicePath: '/here/a.m4a');
      var online = false;
      final service = AttachmentSyncService(
        notes: () => [note],
        resolve: (p) => p.startsWith('http') ? '/here/a.m4a' : p,
        exists: (_) => true,
        upload: (item) async {
          if (!online) throw const SocketException('offline');
          return _link('voice_notes', 'a.m4a');
        },
        apply: (item, url) => note = note.copyWith(voicePath: url),
        download: (_) async {},
      );

      await service.syncNow();
      expect(note.voicePath, '/here/a.m4a');

      online = true;
      await service.syncNow();
      expect(note.voicePath, _link('voice_notes', 'a.m4a'));
    });

    test('downloads cloud files that have no phone copy', () async {
      final downloaded = <String>[];
      final link = _link('photos', 'p.jpg');
      final service = AttachmentSyncService(
        notes: () => [_note('1', imagePath: link)],
        resolve: (p) => p,
        exists: (_) => false,
        upload: (_) async => '',
        apply: (_, __) {},
        download: (url) async => downloaded.add(url),
      );

      await service.syncNow();
      expect(downloaded, [link]);
    });
  });

  test('saving from an old screen does not undo an upload', () {
    final uploaded = _note('1', voicePath: _link('voice_notes', 'a.m4a'));
    final stale = _note('1', title: 'renamed', voicePath: '/here/a.m4a');
    final result = keepUploadedLinks(stale, uploaded);
    expect(result.title, 'renamed');
    expect(result.voicePath, uploaded.voicePath);

    final replaced = _note('1', voicePath: '/here/new.m4a');
    expect(keepUploadedLinks(replaced, uploaded).voicePath, '/here/new.m4a');
  });

  group('NoteAutosaver', () {
    late List<String> calls;
    late String text;

    NoteAutosaver saver({Note? initial}) => NoteAutosaver(
          initial: initial,
          draft: (saved) => initial == null && text.isEmpty
              ? null
              : _note(initial?.id ?? 'new', title: text),
          create: (n) async => calls.add('create ${n.title}'),
          update: (n) async => calls.add('update ${n.title}'),
          delete: (id) async => calls.add('delete $id'),
        );

    setUp(() {
      calls = [];
      text = '';
    });

    test('creates once, then updates only real changes', () {
      final autosave = saver();
      autosave.flush(); // still empty
      text = 'a';
      autosave.flush();
      autosave.flush(); // nothing changed
      text = 'ab';
      autosave.flush();
      expect(calls, ['create a', 'update ab']);
      expect(autosave.createdNote, isTrue);
    });

    test('opening and closing a note writes nothing', () {
      text = 'title';
      final autosave = saver(initial: _note('1'));
      autosave.flush();
      expect(calls, isEmpty);
      expect(autosave.hasChanged, isFalse);
    });

    test('a new note that is cleared again is removed', () {
      final autosave = saver();
      text = 'a';
      autosave.flush();
      text = '';
      autosave.flush();
      expect(calls, ['create a', 'delete new']);
    });

    test('saves by itself after a pause in typing', () async {
      final autosave = saver();
      text = 'hello';
      autosave.schedule();
      expect(calls, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(calls, ['create hello']);
    });
  });
}
