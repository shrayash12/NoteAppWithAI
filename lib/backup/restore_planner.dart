import '../models/note.dart';
import '../models/note_version.dart';
import '../utils/local_files.dart';

enum RestoreMode {
  /// Add what is missing and update older notes. Newer notes on this phone
  /// are kept, and the backup's copy is saved in their Version History.
  merge,

  /// Make this phone match the backup. Notes the backup doesn't have go to
  /// Recently Deleted. Overwritten text is saved in Version History.
  replace,
}

enum NoteAction {
  add,
  /// Already the same: nothing to do. This is what makes retries safe.
  same,
  /// The backup's copy is newer: it replaces the note.
  update,
  /// This phone's copy is newer than the backup's.
  localNewer,
}

class PlannedNote {
  final Note backup;
  final Note? local;
  final NoteAction action;
  const PlannedNote(this.backup, this.local, this.action);
}

class RestorePlan {
  final RestoreMode mode;
  final List<PlannedNote> items;

  /// Notes only on this phone. In replace mode they go to Recently Deleted.
  final List<Note> onlyHere;

  const RestorePlan(this.mode, this.items, this.onlyHere);

  Iterable<PlannedNote> _of(NoteAction a) => items.where((i) => i.action == a);

  int get toAdd => _of(NoteAction.add).length;
  int get toUpdate => _of(NoteAction.update).length;
  int get unchanged => _of(NoteAction.same).length;

  /// Notes that are newer here than in the backup.
  int get newerHere => _of(NoteAction.localNewer).length;
  int get toTrash => mode == RestoreMode.replace
      ? onlyHere.where((n) => !n.isDeleted).length
      : 0;

  /// Whether the notes on this phone change in any way.
  bool get changesAnything =>
      toAdd > 0 ||
      toUpdate > 0 ||
      toTrash > 0 ||
      (mode == RestoreMode.replace && newerHere > 0);
}

/// The moment a note last changed, counting moving it to Recently Deleted.
DateTime lastChange(Note n) {
  final d = n.deletedAt;
  return d != null && d.isAfter(n.updatedAt) ? d : n.updatedAt;
}

/// Whether two copies of a note are the same as far as a backup cares.
/// Attachments are compared by file name, because a phone path and the cloud
/// link of the same file are the same attachment.
bool sameNote(Note a, Note b) {
  String? name(String? p) => p == null || p.isEmpty ? null : LocalFiles.nameOf(p);
  bool sameTime(DateTime? x, DateTime? y) =>
      x == null || y == null ? x == y : x.difference(y).inSeconds.abs() < 1;
  return a.id == b.id &&
      a.title == b.title &&
      a.content == b.content &&
      a.type == b.type &&
      sameTime(a.createdAt, b.createdAt) &&
      sameTime(a.updatedAt, b.updatedAt) &&
      a.folderId == b.folderId &&
      a.isPinned == b.isPinned &&
      a.isFavorite == b.isFavorite &&
      a.isLocked == b.isLocked &&
      a.colorIndex == b.colorIndex &&
      a.ocrText == b.ocrText &&
      sameTime(a.reminderDateTime, b.reminderDateTime) &&
      sameTime(a.deletedAt, b.deletedAt) &&
      name(a.voicePath) == name(b.voicePath) &&
      name(a.imagePath) == name(b.imagePath) &&
      name(a.originalImagePath) == name(b.originalImagePath) &&
      name(a.pdfPath) == name(b.pdfPath) &&
      a.tags.join('\u0000') == b.tags.join('\u0000') &&
      (a.checklistItems?.map((e) => '${e.id}\u0000${e.text}\u0000${e.isChecked}').join('\u0001')) ==
          (b.checklistItems?.map((e) => '${e.id}\u0000${e.text}\u0000${e.isChecked}').join('\u0001'));
}

/// Decides what restoring [backup] does to [local] (active notes and notes in
/// Recently Deleted together). Pure: it changes nothing.
RestorePlan planRestore({
  required List<Note> local,
  required List<Note> backup,
  required RestoreMode mode,
}) {
  final byId = {for (final n in local) n.id: n};
  final items = <PlannedNote>[];
  for (final b in backup) {
    final l = byId[b.id];
    if (l == null) {
      items.add(PlannedNote(b, null, NoteAction.add));
    } else if (sameNote(l, b)) {
      items.add(PlannedNote(b, l, NoteAction.same));
    } else if (lastChange(l).isAfter(lastChange(b))) {
      items.add(PlannedNote(b, l, NoteAction.localNewer));
    } else {
      items.add(PlannedNote(b, l, NoteAction.update));
    }
  }
  final inBackup = {for (final b in backup) b.id};
  return RestorePlan(mode, items, [for (final l in local) if (!inBackup.contains(l.id)) l]);
}

/// The text of [note] as a version, to keep before it is overwritten.
NoteVersion versionOf(Note note, {required String id, required String reason, required DateTime now, String device = ''}) =>
    NoteVersion.fromNote(note, id: id, deviceName: device, reason: reason, now: now);
