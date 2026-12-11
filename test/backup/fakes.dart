import 'dart:io';
import 'dart:typed_data';
import 'package:smartnotes_app/backup/backup_cloud.dart';
import 'package:smartnotes_app/backup/backup_crypto.dart';
import 'package:smartnotes_app/backup/backup_data.dart';
import 'package:smartnotes_app/backup/backup_models.dart';
import 'package:smartnotes_app/backup/backup_service.dart';
import 'package:smartnotes_app/backup/key_store.dart';
import 'package:smartnotes_app/backup/restore_service.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/models/note_version.dart';

class PermissionDenied implements Exception {
  @override
  String toString() => 'permission-denied';
}

/// In-memory cloud. Like the real security rules, it only lets a signed-in
/// account touch its own data: [signedInAs] is who is calling.
class FakeCloud implements BackupCloud {
  String? signedInAs;
  bool offline = false;
  bool failUpload = false;
  int uploadsFailBeforeSuccess = 0;
  bool corruptDownloads = false;

  final Map<String, KeyEnvelope> envelopes = {};
  final Map<String, Map<String, BackupInfo>> records = {};
  final Map<String, Map<String, Uint8List>> files = {};
  final List<String> calls = [];

  void _check(String uid) {
    if (offline) throw const SocketLike();
    if (signedInAs != uid) throw PermissionDenied();
  }

  @override
  Future<KeyEnvelope?> getEnvelope(String uid) async {
    _check(uid);
    return envelopes[uid];
  }

  @override
  Future<void> putEnvelope(String uid, KeyEnvelope e) async {
    _check(uid);
    envelopes[uid] = e;
  }

  @override
  Future<List<BackupInfo>> listBackups(String uid) async {
    _check(uid);
    final all = (records[uid] ?? {}).values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return all;
  }

  @override
  Future<void> beginBackup(String uid, BackupInfo info) async {
    _check(uid);
    calls.add('begin ${info.id}');
    records.putIfAbsent(uid, () => {})[info.id] = info;
  }

  @override
  Future<void> uploadFile(String uid, BackupInfo info, File file,
      {void Function(double progress)? onProgress}) async {
    _check(uid);
    calls.add('upload ${info.id}');
    if (failUpload) throw const SocketLike();
    if (uploadsFailBeforeSuccess > 0) {
      uploadsFailBeforeSuccess--;
      throw const SocketLike();
    }
    files.putIfAbsent(uid, () => {})[info.id] = file.readAsBytesSync();
    onProgress?.call(1);
  }

  @override
  Future<int> storedSize(String uid, BackupInfo info) async {
    _check(uid);
    return files[uid]?[info.id]?.length ?? -1;
  }

  @override
  Future<void> completeBackup(String uid, BackupInfo info) async {
    _check(uid);
    calls.add('complete ${info.id}');
    records[uid]![info.id] = records[uid]![info.id]!
        .copyWith(status: 'complete', sizeBytes: info.sizeBytes, checksum: info.checksum);
  }

  @override
  Future<void> downloadFile(String uid, BackupInfo info, File destination) async {
    _check(uid);
    final bytes = files[uid]?[info.id];
    if (bytes == null) throw StateError('object-not-found');
    final copy = Uint8List.fromList(bytes);
    if (corruptDownloads) copy[copy.length ~/ 2] ^= 0xff;
    destination.writeAsBytesSync(copy);
  }

  @override
  Future<void> deleteBackup(String uid, BackupInfo info) async {
    _check(uid);
    records[uid]?.remove(info.id);
    files[uid]?.remove(info.id);
  }
}

class SocketLike extends SocketExceptionBase {
  const SocketLike();
}

/// A stand-in for SocketException that the app treats as "offline".
class SocketExceptionBase extends SocketException {
  const SocketExceptionBase() : super('offline');
}

class MemoryKeyStore implements SecureKeyStore {
  final Map<String, String> data = {};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

class FakeConnectivity implements BackupConnectivity {
  bool online = true;
  bool wifi = true;
  @override
  Future<bool> isOnline() async => online;
  @override
  Future<bool> isOnWifi() async => wifi;
}

class FakeSource implements BackupSource {
  FakeSource(this.data);
  BackupData data;
  int reads = 0;
  @override
  Future<BackupData> read() async {
    reads++;
    return data;
  }
}

class MemoryAttachments implements AttachmentReader {
  final Map<String, Uint8List> byName = {};
  @override
  Future<Uint8List?> read(String storedPath) async => byName[storedPath.split('/').last.split('?').first];
}

/// A phone's notes, in memory. Behaves like the Firestore target: versions
/// first, then notes; updates raise the revision.
class MemoryTarget implements RestoreTarget {
  final Map<String, Note> notes = {};
  final Map<String, Map<String, NoteVersion>> versions = {};
  final Map<String, Uint8List> files = {};
  Map<String, Object?> settings = {};
  int writeCalls = 0;
  Object? failWith;
  int pendingToReport = 0;

  @override
  Future<List<Note>> currentNotes() async => notes.values.toList();

  @override
  Future<String> storeFile(String name, Uint8List bytes) async {
    files[name] = bytes;
    return '/phone/$name';
  }

  @override
  Future<int> write(RestoreWrites w) async {
    writeCalls++;
    if (failWith != null) throw failWith!;
    for (final v in w.versions) {
      versions.putIfAbsent(v.noteId, () => {})[v.id] = v;
    }
    for (final n in w.create) {
      notes[n.id] = n;
    }
    for (final o in w.overwrite) {
      notes[o.note.id] = o.note.copyWith(revision: o.current.revision + 1);
    }
    for (final n in w.trash) {
      notes[n.id] = n.copyWith(deletedAt: DateTime(2026, 12, 1), revision: n.revision + 1);
    }
    return pendingToReport;
  }

  @override
  Future<void> applySettings(Map<String, Object?> s) async => settings = Map.of(s);
}

Note makeNote(String id,
        {String title = 'Title',
        String content = 'Body',
        DateTime? updated,
        DateTime? deleted,
        String? voice,
        int revision = 1}) =>
    Note(
      id: id,
      title: title,
      content: content,
      type: NoteType.text,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: updated ?? DateTime.utc(2026, 6, 1),
      deletedAt: deleted,
      voicePath: voice,
      revision: revision,
    );
