import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:connectivity_plus/connectivity_plus.dart' as plus;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/note.dart';
import '../utils/device_identity.dart';
import '../utils/local_files.dart';
import 'backup_service.dart';
import 'restore_service.dart';

/// Network type, from the operating system.
class DeviceConnectivity implements BackupConnectivity {
  const DeviceConnectivity();

  @override
  Future<bool> isOnline() async {
    final r = await plus.Connectivity().checkConnectivity();
    return r.any((e) => e != plus.ConnectivityResult.none);
  }

  @override
  Future<bool> isOnWifi() async {
    final r = await plus.Connectivity().checkConnectivity();
    return r.contains(plus.ConnectivityResult.wifi) ||
        r.contains(plus.ConnectivityResult.ethernet);
  }
}

/// Writes a restore into the account's Firestore data, which is exactly what
/// editing notes does. That means:
///  - the phone's own copy updates at once, even offline;
///  - the existing sync sends it to the server later;
///  - a note someone changed elsewhere meanwhile is flagged by the existing
///    conflict detection instead of being overwritten (each overwrite names
///    the revision it was based on).
class FirestoreRestoreTarget implements RestoreTarget {
  FirestoreRestoreTarget(
    this.uid, {
    FirebaseFirestore? firestore,
    this.batchSize = 400,
    this.waitFor = const Duration(seconds: 8),
  }) : _firestore = firestore;

  final String uid;
  final FirebaseFirestore? _firestore;
  final int batchSize;
  final Duration waitFor;
  FirebaseFirestore get _db => _firestore ?? FirebaseFirestore.instance;
  CollectionReference<Map<String, dynamic>> get _notes =>
      _db.collection('users').doc(uid).collection('notes');

  @override
  Future<List<Note>> currentNotes() async {
    final snap = await _notes.get();
    return [for (final d in snap.docs) Note.fromFirestore(d.data(), d.id)];
  }

  @override
  Future<String> storeFile(String name, Uint8List bytes) async {
    final path = LocalFiles.pathFor(name);
    final file = File(path);
    if (file.existsSync() && file.lengthSync() == bytes.length) return path;
    await file.writeAsBytes(bytes, flush: true);
    return path;
  }

  Map<String, dynamic> _revision(int base) => {
        'revision': FieldValue.increment(1),
        'baseRevision': base,
        'lastDeviceId': DeviceIdentity.idOrEmpty,
        'lastDeviceName': DeviceIdentity.label,
      };

  @override
  Future<int> write(RestoreWrites w) async {
    final ops = <void Function(WriteBatch)>[
      // Versions first, so text is saved before the note that replaces it.
      for (final v in w.versions)
        (b) => b.set(_notes.doc(v.noteId).collection('versions').doc(v.id), v.toFirestore()),
      for (final n in w.create)
        (b) => b.set(_notes.doc(n.id), {
              ...n.toFirestoreForCreate(),
              'lastDeviceId': DeviceIdentity.idOrEmpty,
              'lastDeviceName': DeviceIdentity.label,
            }),
      for (final o in w.overwrite)
        (b) => b.update(_notes.doc(o.note.id), {
              ...o.note.toFirestore(),
              'deletedAt': o.note.deletedAt == null
                  ? FieldValue.delete()
                  : Timestamp.fromDate(o.note.deletedAt!),
              ..._revision(o.current.revision),
            }),
      for (final n in w.trash)
        (b) => b.update(_notes.doc(n.id), {
              'deletedAt': Timestamp.fromDate(DateTime.now()),
              ..._revision(n.revision),
            }),
    ];
    var waiting = 0;
    var offline = false;
    for (var i = 0; i < ops.length; i += batchSize) {
      final batch = _db.batch();
      final end = i + batchSize < ops.length ? i + batchSize : ops.length;
      for (var j = i; j < end; j++) {
        ops[j](batch);
      }
      final commit = batch.commit();
      if (offline) {
        // Already known to be offline: queue it without waiting.
        unawaited(commit.catchError(
            (Object e) => debugPrint('Restore write queued: ${e.runtimeType}')));
        waiting += end - i;
        continue;
      }
      try {
        await commit.timeout(waitFor);
      } on TimeoutException {
        offline = true; // saved on this phone, waiting for the server
        waiting += end - i;
      }
    }
    return waiting;
  }

  @override
  Future<void> applySettings(Map<String, Object?> settings) async {
    final p = await SharedPreferences.getInstance();
    for (final e in settings.entries) {
      final v = e.value;
      if (v is bool) await p.setBool(e.key, v);
      if (v is int) await p.setInt(e.key, v);
      if (v is List<String>) await p.setStringList(e.key, v);
    }
  }
}
