import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../models/note.dart';
import '../models/note_version.dart';
import '../utils/local_files.dart';
import 'backup_cloud.dart';
import 'backup_container.dart';
import 'backup_crypto.dart';
import 'backup_data.dart';
import 'backup_keys.dart';
import 'backup_models.dart';
import 'restore_planner.dart';

/// Where restored data is written. The app's version writes to Firestore (so
/// the normal sync, conflict detection and Version History all apply); tests
/// use an in-memory one.
abstract class RestoreTarget {
  /// Notes on this phone: active and in Recently Deleted.
  Future<List<Note>> currentNotes();

  /// Saves an attachment on this phone and returns its path there. Does
  /// nothing and returns the existing path if the same file is already there.
  Future<String> storeFile(String name, Uint8List bytes);

  /// Writes all of these in as few round trips as possible. Versions must be
  /// written before the notes they protect. Returns how many writes are still
  /// waiting for the server (nonzero when offline).
  Future<int> write(RestoreWrites writes);

  /// Applies the settings that are part of a backup.
  Future<void> applySettings(Map<String, Object?> settings);
}

class RestoreWrites {
  final List<Note> create = [];

  /// Notes to overwrite, with the copy they replace (for the revision base).
  final List<({Note note, Note current})> overwrite = [];

  /// Notes to move to Recently Deleted.
  final List<Note> trash = [];
  final List<NoteVersion> versions = [];
  int get count => create.length + overwrite.length + trash.length + versions.length;
}

/// A backup that has been downloaded, opened and checked, waiting for the
/// person to confirm.
class StagedRestore {
  final BackupInfo info;
  final List<Note> notes;
  final Map<String, List<NoteVersion>> versions;
  final Map<String, Object?> settings;
  final Directory _dir;
  final ContainerReader _reader;
  StagedRestore._(this.info, this.notes, this.versions, this.settings, this._dir, this._reader);

  int get fileCount => _reader.names.where((n) => n.startsWith('files/')).length;
}

class RestoreResult {
  final int added;
  final int updated;
  final int unchanged;
  final int keptNewer;
  final int movedToTrash;
  final int versionsSaved;
  final int filesRestored;
  final int waitingForServer;
  const RestoreResult({
    this.added = 0,
    this.updated = 0,
    this.unchanged = 0,
    this.keptNewer = 0,
    this.movedToTrash = 0,
    this.versionsSaved = 0,
    this.filesRestored = 0,
    this.waitingForServer = 0,
  });
}

/// Downloads, checks and applies a backup.
///
/// Order of events, and what protects the person's data at each step:
///  1. Download and check the file's checksum  – nothing on the phone changes.
///  2. Decrypt into a private temp folder       – nothing on the phone changes.
///  3. Open and verify every entry, parse notes – nothing on the phone changes.
///  4. [plan] shows what would happen           – nothing on the phone changes.
///  5. [apply] (after the person confirms): older text is saved to Version
///     History first, notes the backup lacks go to Recently Deleted (never
///     deleted outright), and every write is repeatable, so an interrupted
///     restore can simply be run again.
class RestoreService extends ChangeNotifier {
  RestoreService({
    required this.cloud,
    required this.keys,
    required this.target,
    BackupCrypto? crypto,
    DateTime Function()? clock,
    Future<Directory> Function()? makeTempDir,
    this.deviceName = '',
    this.onRemindersChanged,
  })  : crypto = crypto ?? keys.crypto,
        _clock = clock ?? DateTime.now,
        _makeTempDir = makeTempDir ?? (() => Directory.systemTemp.createTemp('snotes_restore_'));

  final BackupCloud cloud;
  final BackupKeyManager keys;
  final RestoreTarget target;
  final BackupCrypto crypto;
  final String deviceName;
  final DateTime Function() _clock;
  final Future<Directory> Function() _makeTempDir;

  /// Called with restored notes that have a reminder, so alarms are set again.
  final Future<void> Function(List<Note> notes)? onRemindersChanged;

  BackupStatus _status = BackupStatus.idle;
  BackupProblem? _problem;
  String _step = '';
  BackupStatus get status => _status;
  BackupProblem? get problem => _problem;

  /// A short name for what is happening now.
  String get step => _step;

  void _set(BackupStatus s, [String step = '']) {
    _status = s;
    _step = step;
    notifyListeners();
  }

  // ── 1–3: get it, check it ────────────────────────────────────────────────

  Future<StagedRestore> stage(String uid, BackupInfo info) async {
    _problem = null;
    Directory? dir;
    try {
      _set(BackupStatus.restoring, 'download');
      if (info.userId != uid) {
        throw const BackupException(BackupProblem.permissionDenied);
      }
      if (!info.isComplete) throw const BackupException(BackupProblem.backupDamaged);
      final master = await keys.masterKey(uid);
      if (master == null) throw const BackupException(BackupProblem.needsRecoveryKey);

      dir = await _makeTempDir();
      final encrypted = File('${dir.path}/backup.snbk');
      try {
        await cloud.downloadFile(uid, info, encrypted);
      } on BackupException {
        rethrow;
      } catch (e) {
        throw BackupException(_isOffline(e) ? BackupProblem.noInternet : BackupProblem.other);
      }

      // The checksum catches a file damaged in storage or on the way.
      if (info.checksum.isNotEmpty && await _sha256(encrypted) != info.checksum) {
        throw const BackupException(BackupProblem.backupDamaged, 'checksum');
      }

      _set(BackupStatus.restoring, 'decrypt');
      final plain = File('${dir.path}/backup.plain');
      try {
        await crypto.decryptFile(source: encrypted, destination: plain, masterKey: master);
      } on BackupCryptoException {
        throw const BackupException(BackupProblem.backupDamaged, 'decrypt');
      }
      await encrypted.delete();

      _set(BackupStatus.restoring, 'verify');
      final reader = ContainerReader.open(plain);
      reader.verifyAll();
      final staged = _parse(uid, info, dir, reader);
      return staged;
    } on BackupFormatException catch (e) {
      await _cleanup(dir);
      _fail(e.message.contains('newer version') ? BackupProblem.backupTooNew : BackupProblem.backupDamaged);
      throw BackupException(_problem!);
    } on BackupException catch (e) {
      await _cleanup(dir);
      _fail(e.problem);
      rethrow;
    } catch (e) {
      await _cleanup(dir);
      debugPrint('Restore could not start (${e.runtimeType})');
      _fail(BackupProblem.other);
      throw const BackupException(BackupProblem.other);
    }
  }

  void _fail(BackupProblem p) {
    _problem = p;
    _set(BackupStatus.restoreFailed);
  }

  StagedRestore _parse(String uid, BackupInfo info, Directory dir, ContainerReader reader) {
    final meta = reader.info;
    // A backup file from another account must never be restored here.
    if (meta['userId'] != uid || meta['backupId'] != info.id) {
      throw const BackupFormatException('This backup does not belong to this account.');
    }
    final notesJson = reader.readJson('notes.json');
    if (notesJson is! List) throw const BackupFormatException('The backup is damaged.');
    final notes = <Note>[];
    final seen = <String>{};
    for (final raw in notesJson) {
      final Note note;
      try {
        note = Note.fromJson(Map<String, dynamic>.from(raw as Map));
      } catch (_) {
        throw const BackupFormatException('A note in the backup is not readable.');
      }
      if (!isSafeId(note.id) || !seen.add(note.id)) {
        throw const BackupFormatException('The backup is damaged.');
      }
      notes.add(note);
    }
    final versionsJson = reader.readJson('versions.json');
    final versions = <String, List<NoteVersion>>{};
    if (versionsJson is Map) {
      for (final e in versionsJson.entries) {
        if (!seen.contains(e.key)) continue; // versions of an unknown note are ignored
        try {
          versions[e.key as String] = [
            for (final v in e.value as List)
              NoteVersion.fromJson(Map<String, dynamic>.from(v as Map)),
          ].where((v) => isSafeId(v.id) && v.noteId == e.key).toList();
        } catch (_) {
          throw const BackupFormatException('A saved version in the backup is not readable.');
        }
      }
    }
    final settingsJson = reader.readJson('settings.json');
    final settings = <String, Object?>{};
    if (settingsJson is Map) {
      for (final e in settingsJson.entries) {
        final kind = backedUpSettings[e.key];
        final v = e.value;
        if (kind == 'bool' && v is bool) settings[e.key as String] = v;
        if (kind == 'int' && v is int) settings[e.key as String] = v;
        if (kind == 'list' && v is List && v.every((x) => x is String)) {
          settings[e.key as String] = List<String>.from(v);
        }
      }
    }
    return StagedRestore._(info, notes, versions, settings, dir, reader);
  }

  /// Removes the working files. Call when the person cancels or when done.
  Future<void> discard(StagedRestore staged) => _cleanup(staged._dir);

  Future<void> _cleanup(Directory? dir) async {
    if (dir == null) return;
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  // ── 4: what would happen ─────────────────────────────────────────────────

  Future<RestorePlan> plan(StagedRestore staged, RestoreMode mode) async =>
      planRestore(local: await target.currentNotes(), backup: staged.notes, mode: mode);

  // ── 5: do it ─────────────────────────────────────────────────────────────

  /// Applies [plan]. Safe to run again after an interruption.
  Future<RestoreResult> apply(String uid, StagedRestore staged, RestorePlan plan) async {
    final prefs = await SharedPreferences.getInstance();
    final journal = 'restore_journal_$uid';
    try {
      // Written first, so an interruption is noticed on the next start.
      await prefs.setString(journal,
          jsonEncode({'backupId': staged.info.id, 'mode': plan.mode.name, 'at': _clock().toIso8601String()}));

      _set(BackupStatus.restoring, 'files');
      var files = 0;
      final restored = <Note>[];
      final writes = RestoreWrites();
      final now = _clock();
      var keptNewer = 0;
      String versionId(String noteId, String tag) =>
          // The same id every time, so repeating a restore adds nothing.
          const Uuid().v5(Namespace.url.value, 'smartnotes:${staged.info.id}:$noteId:$tag');

      for (final item in plan.items) {
        final b = item.backup;
        final l = item.local;
        switch (item.action) {
          case NoteAction.same:
            break;
          case NoteAction.add:
            final note = await _withFiles(staged, b, null, (n) => files += n);
            writes.create.add(note);
            restored.add(note);
          case NoteAction.update:
            writes.versions.add(_keep(l!, VersionReason.beforeRestore, versionId(l.id, 'before'), now));
            final note = await _withFiles(staged, b, l, (n) => files += n);
            writes.overwrite.add((note: note, current: l));
            restored.add(note);
          case NoteAction.localNewer:
            if (plan.mode == RestoreMode.replace) {
              writes.versions.add(_keep(l!, VersionReason.beforeRestore, versionId(l.id, 'before'), now));
              final note = await _withFiles(staged, b, l, (n) => files += n);
              writes.overwrite.add((note: note, current: l));
              restored.add(note);
            } else {
              // Keep the newer text here, and keep the backup's copy too.
              keptNewer++;
              writes.versions.add(_keep(b, VersionReason.backup, versionId(b.id, 'backup'), now,
                  at: b.updatedAt));
            }
        }
        // The backup's own saved versions come along for notes it touches.
        if (item.action != NoteAction.same) {
          for (final v in staged.versions[b.id] ?? const <NoteVersion>[]) {
            writes.versions.add(v);
          }
        }
      }
      if (plan.mode == RestoreMode.replace) {
        writes.trash.addAll(plan.onlyHere.where((n) => !n.isDeleted));
      }

      _set(BackupStatus.restoring, 'apply');
      final waiting = await target.write(writes);
      await target.applySettings(staged.settings);
      try {
        await onRemindersChanged?.call(restored);
      } catch (_) {} // an alarm problem never undoes a restore

      await prefs.remove(journal);
      _set(BackupStatus.restoreCompleted);
      await discard(staged);
      return RestoreResult(
        added: plan.toAdd,
        updated: plan.toUpdate + (plan.mode == RestoreMode.replace ? plan.newerHere : 0),
        unchanged: plan.unchanged,
        keptNewer: keptNewer,
        movedToTrash: writes.trash.length,
        versionsSaved: writes.versions.length,
        filesRestored: files,
        waitingForServer: waiting,
      );
    } catch (e) {
      debugPrint('Restore did not finish (${e.runtimeType})');
      _fail(e is BackupException ? e.problem : BackupProblem.other);
      rethrow;
    }
  }

  NoteVersion _keep(Note note, String reason, String id, DateTime now, {DateTime? at}) =>
      NoteVersion.fromNote(note, id: id, deviceName: deviceName, reason: reason, now: at ?? now);

  /// [note] with its attachments saved on this phone and pointing there.
  Future<Note> _withFiles(
      StagedRestore staged, Note note, Note? current, void Function(int) count) async {
    Future<String?> fix(String? stored, String? currentValue) async {
      if (stored == null || stored.isEmpty) return stored;
      final name = LocalFiles.nameOf(stored);
      // Same file already on the note here: keep what it points at (it may be
      // an uploaded link, which saves uploading it again).
      if (currentValue != null && currentValue.isNotEmpty && LocalFiles.nameOf(currentValue) == name) {
        return currentValue;
      }
      if (!isSafeFileName(name) || !staged._reader.has('files/$name')) return stored;
      final path = await target.storeFile(name, staged._reader.read('files/$name'));
      count(1);
      return path;
    }

    return Note(
      id: note.id,
      title: note.title,
      content: note.content,
      type: note.type,
      createdAt: note.createdAt,
      updatedAt: note.updatedAt,
      folderId: note.folderId,
      isPinned: note.isPinned,
      isFavorite: note.isFavorite,
      isLocked: note.isLocked,
      voicePath: await fix(note.voicePath, current?.voicePath),
      imagePath: await fix(note.imagePath, current?.imagePath),
      originalImagePath: await fix(note.originalImagePath, current?.originalImagePath),
      pdfPath: await fix(note.pdfPath, current?.pdfPath),
      checklistItems: note.checklistItems,
      colorIndex: note.colorIndex,
      tags: note.tags,
      ocrText: note.ocrText,
      reminderDateTime: note.reminderDateTime,
      deletedAt: note.deletedAt,
      revision: note.revision,
    );
  }

  /// Whether a restore was started and never finished.
  static Future<bool> wasInterrupted(String uid) async =>
      (await SharedPreferences.getInstance()).containsKey('restore_journal_$uid');

  static Future<void> clearInterrupted(String uid) async =>
      (await SharedPreferences.getInstance()).remove('restore_journal_$uid');

  static Future<String> _sha256(File f) async {
    final sink = _DigestSink();
    final conv = hash.sha256.startChunkedConversion(sink);
    await for (final chunk in f.openRead()) {
      conv.add(chunk);
    }
    conv.close();
    return sink.digest.toString();
  }

  static bool _isOffline(Object e) {
    if (e is SocketException || e is TimeoutException) return true;
    final t = e.runtimeType.toString();
    if (t.contains('FirebaseException')) {
      final code = (e as dynamic).code as String;
      return code == 'unavailable' || code == 'network-request-failed' || code == 'retry-limit-exceeded';
    }
    return false;
  }
}

class _DigestSink implements Sink<hash.Digest> {
  late hash.Digest digest;
  @override
  void add(hash.Digest data) => digest = data;
  @override
  void close() {}
}
