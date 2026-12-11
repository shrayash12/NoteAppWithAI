import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/note.dart';
import '../models/note_version.dart';
import '../utils/file_helper.dart' as file_helper;
import '../utils/local_files.dart';
import '../utils/storage_helper.dart';
import 'backup_container.dart';
import 'backup_policy.dart';

/// Preferences that are part of a backup. Security settings (app lock,
/// biometrics) and notification permission are deliberately left out.
const backedUpSettings = <String, String>{
  'darkMode': 'bool',
  'themeColorIndex': 'int',
  'gridView': 'bool',
  'groupByDate': 'bool',
  'reminderHour': 'int',
  'reminderMinute': 'int',
  'notes_custom_order': 'list',
};

/// Everything one backup holds, read at one moment.
class BackupData {
  /// Notes and notes in Recently Deleted.
  final List<Note> notes;
  final Map<String, List<NoteVersion>> versions;
  final Map<String, Object?> settings;

  /// Notes with changes the server has not confirmed yet. They are in the
  /// backup anyway, because the backup is made from this phone's own copy.
  final int pendingNotes;

  const BackupData({
    required this.notes,
    this.versions = const {},
    this.settings = const {},
    this.pendingNotes = 0,
  });

  int get versionCount => versions.values.fold(0, (a, b) => a + b.length);

  /// Changes whenever anything a backup would hold changes.
  String get fingerprint => hash.sha256
      .convert(utf8.encode(jsonEncode([
        dataFingerprint(notes),
        versionCount,
        jsonEncode(settings),
      ])))
      .toString();
}

/// Reads the data to back up. One consistent copy per call.
abstract class BackupSource {
  Future<BackupData> read();
}

/// Reads this phone's copy of the account from Firestore. That copy already
/// includes changes that haven't reached the server yet, so a backup made
/// offline-first never leaves recent edits out.
class FirestoreBackupSource implements BackupSource {
  FirestoreBackupSource(this.uid, {FirebaseFirestore? firestore, Future<SharedPreferences>? prefs})
      : _firestore = firestore,
        _prefs = prefs;

  final String uid;
  final FirebaseFirestore? _firestore;
  final Future<SharedPreferences>? _prefs;
  FirebaseFirestore get _db => _firestore ?? FirebaseFirestore.instance;

  @override
  Future<BackupData> read() async {
    final notesRef = _db.collection('users').doc(uid).collection('notes');
    final snap = await notesRef.get();
    final notes = <Note>[];
    var pending = 0;
    for (final doc in snap.docs) {
      notes.add(Note.fromFirestore(doc.data(), doc.id));
      if (doc.metadata.hasPendingWrites) pending++;
    }
    final versions = <String, List<NoteVersion>>{};
    for (final note in notes) {
      if (note.revision <= 0) continue; // never edited: no versions exist
      try {
        final v = await notesRef.doc(note.id).collection('versions').get();
        if (v.docs.isNotEmpty) {
          versions[note.id] = [
            for (final d in v.docs) NoteVersion.fromFirestore(d.data(), d.id, note.id),
          ];
        }
      } catch (e) {
        debugPrint('Backup: versions of one note unavailable (${e.runtimeType})');
        rethrow; // a backup with silent gaps would not be a backup
      }
    }
    final prefs = await (_prefs ?? SharedPreferences.getInstance());
    return BackupData(
      notes: notes,
      versions: versions,
      settings: readBackedUpSettings(prefs),
      pendingNotes: pending,
    );
  }
}

Map<String, Object?> readBackedUpSettings(SharedPreferences prefs) => {
      for (final e in backedUpSettings.entries)
        if (prefs.containsKey(e.key)) e.key: prefs.get(e.key),
    };

/// Gets the bytes of an attachment, from the phone or from the cloud.
abstract class AttachmentReader {
  /// Null if the file can't be found or fetched.
  Future<Uint8List?> read(String storedPath);
}

class DeviceAttachmentReader implements AttachmentReader {
  const DeviceAttachmentReader();

  @override
  Future<Uint8List?> read(String storedPath) async {
    try {
      final local = LocalFiles.resolve(storedPath);
      if (!LocalFiles.isRemote(local)) {
        return await file_helper.getFileBytes(local);
      }
      return await StorageHelper.downloadFromFirebase(local);
    } catch (e) {
      debugPrint('Backup: an attachment could not be read (${e.runtimeType})');
      return null;
    }
  }
}

/// Which stored attachment paths a note has.
List<String> attachmentPaths(Note n) => [
      for (final p in [n.voicePath, n.imagePath, n.originalImagePath, n.pdfPath])
        if (p != null && p.isNotEmpty) p,
    ];

class BuiltBackup {
  final int noteCount;
  final int trashedCount;
  final int attachmentCount;
  final int missingAttachments;
  final int versionCount;
  const BuiltBackup({
    required this.noteCount,
    required this.trashedCount,
    required this.attachmentCount,
    required this.missingAttachments,
    required this.versionCount,
  });
}

/// A file name that is safe to use inside the app's folder.
bool isSafeFileName(String name) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9._ \-()]{0,150}$').hasMatch(name) &&
    !name.contains('..');

/// A note id that is safe to use as a document id.
bool isSafeId(String id) => RegExp(r'^[A-Za-z0-9_\-]{1,128}$').hasMatch(id);

/// Writes [data] and its attachments into one container file.
Future<BuiltBackup> buildBackupContainer({
  required BackupData data,
  required AttachmentReader attachments,
  required File output,
  required String backupId,
  required String userId,
  required String keyId,
  required String appVersion,
  required String deviceName,
  required DateTime now,
}) async {
  final writer = ContainerWriter(output, formatVersion: ContainerWriter.formatVersionCurrent);
  try {
    writer.addJson('notes.json', [for (final n in data.notes) n.toJson()]);
    writer.addJson('versions.json', {
      for (final e in data.versions.entries) e.key: [for (final v in e.value) v.toJson()],
    });
    writer.addJson('settings.json', data.settings);

    final done = <String>{};
    var stored = 0, missing = 0;
    for (final note in data.notes) {
      for (final path in attachmentPaths(note)) {
        final name = LocalFiles.nameOf(path);
        if (!isSafeFileName(name) || !done.add(name)) continue;
        final bytes = await attachments.read(path);
        if (bytes == null) {
          missing++;
        } else {
          writer.addBytes('files/$name', bytes);
          stored++;
        }
      }
    }
    writer.close({
      'backupId': backupId,
      'userId': userId,
      'keyId': keyId,
      'createdAt': now.toUtc().toIso8601String(),
      'appVersion': appVersion,
      'deviceName': deviceName,
      'noteCount': data.notes.where((n) => !n.isDeleted).length,
      'trashedCount': data.notes.where((n) => n.isDeleted).length,
      'attachmentCount': stored,
      'missingAttachments': missing,
      'versionCount': data.versionCount,
      'pendingNotes': data.pendingNotes,
    });
    return BuiltBackup(
      noteCount: data.notes.where((n) => !n.isDeleted).length,
      trashedCount: data.notes.where((n) => n.isDeleted).length,
      attachmentCount: stored,
      missingAttachments: missing,
      versionCount: data.versionCount,
    );
  } catch (_) {
    writer.abort();
    rethrow;
  }
}
