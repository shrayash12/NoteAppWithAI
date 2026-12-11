import '../models/note.dart';
import '../models/note_version.dart';

/// How long a note stays in Recently Deleted before it is removed for good.
const Duration trashRetention = Duration(days: 30);

bool isTrashExpired(Note note, DateTime now, {Duration retention = trashRetention}) {
  final deletedAt = note.deletedAt;
  return deletedAt != null && now.difference(deletedAt) >= retention;
}

/// Limits for saved versions. Change them here.
class VersionPolicy {
  /// The most versions kept for one note.
  final int maxVersions;

  /// Versions older than this are removed.
  final Duration maxAge;

  /// How long someone edits before a version is saved on its own.
  final Duration snapshotInterval;

  const VersionPolicy({
    this.maxVersions = 30,
    this.maxAge = const Duration(days: 90),
    this.snapshotInterval = const Duration(minutes: 5),
  });

  static const standard = VersionPolicy();
}

/// Versions to delete, given all of a note's versions in any order.
///
/// Keeps the newest [VersionPolicy.maxVersions] that are younger than
/// [VersionPolicy.maxAge]. The newest version is always kept, so a note that
/// hasn't been touched for months still has something to go back to.
List<NoteVersion> versionsToPrune(
  List<NoteVersion> versions,
  DateTime now,
  VersionPolicy policy,
) {
  final newestFirst = [...versions]
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final prune = <NoteVersion>[];
  for (var i = 0; i < newestFirst.length; i++) {
    final tooMany = i >= policy.maxVersions;
    final tooOld = now.difference(newestFirst[i].createdAt) > policy.maxAge;
    if (i > 0 && (tooMany || tooOld)) prune.add(newestFirst[i]);
  }
  return prune;
}

/// Phone paths and cloud links used by [removed] that no note in [remaining]
/// still uses. Only these may be deleted along with the note.
Set<String> unsharedFiles(Iterable<Note> removed, Iterable<Note> remaining,
    String Function(String path) nameOf) {
  Iterable<String> pathsOf(Note n) => [
        n.voicePath,
        n.imagePath,
        n.originalImagePath,
        n.pdfPath,
      ].whereType<String>().where((p) => p.isNotEmpty);

  final stillUsed = {for (final n in remaining) ...pathsOf(n).map(nameOf)};
  return {
    for (final n in removed)
      for (final p in pathsOf(n))
        if (!stillUsed.contains(nameOf(p))) p,
  };
}
