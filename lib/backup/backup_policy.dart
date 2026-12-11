import 'dart:convert';
import 'package:crypto/crypto.dart' as hash;
import '../models/note.dart';
import 'backup_models.dart';

/// How many backups are kept, and when automatic backups run. Change them here.
class BackupPolicy {
  /// Backups are never removed while there are no more than this many.
  final int keepAtLeast;

  /// Backups younger than this are never removed, however many there are.
  final Duration keepYoungerThan;

  /// After a change, wait this long without further changes before backing up,
  /// so typing never causes a backup.
  final Duration quietPeriod;

  /// Automatic backups are at least this far apart.
  final Duration minInterval;

  /// Even with no changes, a backup check is made this often.
  final Duration checkEvery;

  const BackupPolicy({
    this.keepAtLeast = 10,
    this.keepYoungerThan = const Duration(days: 30),
    this.quietPeriod = const Duration(minutes: 2),
    this.minInterval = const Duration(hours: 6),
    this.checkEvery = const Duration(hours: 24),
  });

  static const standard = BackupPolicy();
}

/// Which complete backups may be removed.
///
/// The newest [BackupPolicy.keepAtLeast] stay, and so does anything younger
/// than [BackupPolicy.keepYoungerThan]. Only older backups beyond that go.
/// Backups that never finished uploading are cleaned up once they are old
/// enough that the upload can't still be running.
List<BackupInfo> backupsToPrune(
  List<BackupInfo> all,
  DateTime now,
  BackupPolicy policy,
) {
  final complete = all.where((b) => b.isComplete).toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final prune = <BackupInfo>[];
  for (var i = 0; i < complete.length; i++) {
    final young = now.difference(complete[i].createdAt) < policy.keepYoungerThan;
    if (i >= policy.keepAtLeast && !young) prune.add(complete[i]);
  }
  for (final b in all) {
    if (!b.isComplete && now.difference(b.createdAt) > const Duration(days: 1)) {
      prune.add(b);
    }
  }
  return prune;
}

/// Should an automatic backup run now?
bool shouldBackUpNow({
  required DateTime now,
  required DateTime? lastBackupAt,
  required DateTime? lastChangeAt,
  required bool changedSinceBackup,
  required BackupPolicy policy,
}) {
  if (lastBackupAt == null) return true; // never backed up
  if (changedSinceBackup) {
    final quiet = lastChangeAt == null ||
        now.difference(lastChangeAt) >= policy.quietPeriod;
    final spaced = now.difference(lastBackupAt) >= policy.minInterval;
    return quiet && spaced;
  }
  return false;
}

/// When the next automatic backup could happen, for the screen.
DateTime? nextBackupAt({
  required DateTime now,
  required DateTime? lastBackupAt,
  required bool changedSinceBackup,
  required BackupPolicy policy,
}) {
  if (lastBackupAt == null) return now;
  if (!changedSinceBackup) return lastBackupAt.add(policy.checkEvery);
  final spaced = lastBackupAt.add(policy.minInterval);
  return spaced.isAfter(now) ? spaced : now.add(policy.quietPeriod);
}

/// A short code for "the data a backup would contain", so an unchanged account
/// isn't backed up again. It has to change when anything a backup holds
/// changes, and only then.
String dataFingerprint(Iterable<Note> notes, {int attachmentCount = 0}) {
  final sorted = notes.toList()..sort((a, b) => a.id.compareTo(b.id));
  final parts = [
    for (final n in sorted)
      [
        n.id,
        n.revision,
        n.updatedAt.millisecondsSinceEpoch,
        n.deletedAt?.millisecondsSinceEpoch,
        n.title,
        n.content.length,
        n.isPinned,
        n.isFavorite,
        n.folderId,
        n.voicePath,
        n.imagePath,
        n.pdfPath,
        n.tags.join(','),
        n.checklistItems?.map((e) => '${e.id}${e.isChecked}${e.text}').join(),
      ].join('|'),
  ];
  return hash.sha256.convert(utf8.encode(parts.join('\n'))).toString();
}
