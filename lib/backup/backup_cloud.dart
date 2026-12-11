import 'dart:async';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'backup_crypto.dart';
import 'backup_models.dart';

/// Where backups are kept. Every call is for one account; a backup is only
/// ever reached through its owner's id.
abstract class BackupCloud {
  /// The locked master key, or null if none was set up.
  Future<KeyEnvelope?> getEnvelope(String uid);
  Future<void> putEnvelope(String uid, KeyEnvelope envelope);

  Future<List<BackupInfo>> listBackups(String uid);

  /// Records that a backup upload is starting. Safe to repeat for the same id.
  Future<void> beginBackup(String uid, BackupInfo info);
  Future<void> uploadFile(String uid, BackupInfo info, File file,
      {void Function(double progress)? onProgress});

  /// Size of the file now in storage.
  Future<int> storedSize(String uid, BackupInfo info);

  /// Marks the backup complete. Returns only after the server has stored the
  /// change; throws if it could not.
  Future<void> completeBackup(String uid, BackupInfo info);
  Future<void> downloadFile(String uid, BackupInfo info, File destination);
  Future<void> deleteBackup(String uid, BackupInfo info);
}

/// Firestore holds the small records; Cloud Storage holds the encrypted files.
///
///     users/{uid}/backups/{backupId}      what a backup is (no note text)
///     users/{uid}/security/backupKey      the locked master key
///     backups/{uid}/{backupId}.snbk       the encrypted backup file
class FirebaseBackupCloud implements BackupCloud {
  FirebaseBackupCloud({FirebaseFirestore? firestore, FirebaseStorage? storage})
      : _firestore = firestore,
        _storage = storage;

  final FirebaseFirestore? _firestore;
  final FirebaseStorage? _storage;
  FirebaseFirestore get _db => _firestore ?? FirebaseFirestore.instance;
  FirebaseStorage get _bucket => _storage ?? FirebaseStorage.instance;

  static String pathFor(String uid, String backupId) => 'backups/$uid/$backupId.snbk';

  DocumentReference<Map<String, dynamic>> _keyDoc(String uid) =>
      _db.collection('users').doc(uid).collection('security').doc('backupKey');

  CollectionReference<Map<String, dynamic>> _backups(String uid) =>
      _db.collection('users').doc(uid).collection('backups');

  @override
  Future<KeyEnvelope?> getEnvelope(String uid) async {
    final doc = await _keyDoc(uid).get(const GetOptions(source: Source.server));
    final data = doc.data();
    return data == null ? null : KeyEnvelope.fromMap(data);
  }

  @override
  Future<void> putEnvelope(String uid, KeyEnvelope envelope) async {
    // A transaction needs the server, so this fails when offline instead of
    // quietly waiting in a queue: the screen must know the key was saved.
    await _db.runTransaction((t) async {
      t.set(_keyDoc(uid), {
        ...envelope.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  @override
  Future<List<BackupInfo>> listBackups(String uid) async {
    final snap = await _backups(uid)
        .orderBy('createdAt', descending: true)
        .get(const GetOptions(source: Source.server));
    return [for (final d in snap.docs) BackupInfo.fromMap(d.id, d.data())];
  }

  @override
  Future<void> beginBackup(String uid, BackupInfo info) async {
    await _db.runTransaction((t) async {
      t.set(_backups(uid).doc(info.id), info.toMap());
    });
  }

  @override
  Future<void> uploadFile(String uid, BackupInfo info, File file,
      {void Function(double progress)? onProgress}) async {
    final task = _bucket.ref(pathFor(uid, info.id)).putFile(
          file,
          SettableMetadata(
            contentType: 'application/octet-stream',
            customMetadata: {'backupId': info.id},
          ),
        );
    final sub = task.snapshotEvents.listen((s) {
      if (s.totalBytes > 0) onProgress?.call(s.bytesTransferred / s.totalBytes);
    });
    try {
      await task;
    } finally {
      await sub.cancel();
    }
  }

  @override
  Future<int> storedSize(String uid, BackupInfo info) async =>
      (await _bucket.ref(pathFor(uid, info.id)).getMetadata()).size ?? -1;

  @override
  Future<void> completeBackup(String uid, BackupInfo info) async {
    await _db.runTransaction((t) async {
      t.update(_backups(uid).doc(info.id), {
        'status': 'complete',
        'sizeBytes': info.sizeBytes,
        'checksum': info.checksum,
        'completedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  @override
  Future<void> downloadFile(String uid, BackupInfo info, File destination) async {
    await _bucket.ref(pathFor(uid, info.id)).writeToFile(destination);
  }

  @override
  Future<void> deleteBackup(String uid, BackupInfo info) async {
    try {
      await _bucket.ref(pathFor(uid, info.id)).delete();
    } on FirebaseException catch (e) {
      if (e.code != 'object-not-found') rethrow;
    }
    await _backups(uid).doc(info.id).delete();
  }
}
