import 'package:cloud_firestore/cloud_firestore.dart';
import 'note.dart';

/// One side of a conflict: a note as one device left it.
class ConflictSide {
  final String title;
  final String content;
  final List<ChecklistItem>? checklistItems;
  final List<String> tags;

  /// When this side moved the note to Recently Deleted; null if it didn't.
  final DateTime? deletedAt;
  final String deviceId;
  final String deviceName;
  final DateTime? updatedAt;
  final int revision;

  const ConflictSide({
    required this.title,
    required this.content,
    this.checklistItems,
    this.tags = const [],
    this.deletedAt,
    this.deviceId = '',
    this.deviceName = '',
    this.updatedAt,
    this.revision = 0,
  });

  bool get isDeleted => deletedAt != null;

  /// The text shown in a preview.
  String get previewText {
    final items = checklistItems;
    if (items != null && items.isNotEmpty) {
      return items.map((e) => '${e.isChecked ? '☑' : '☐'} ${e.text}').join('\n');
    }
    return content;
  }

  factory ConflictSide.fromMap(Map<String, dynamic> data) => ConflictSide(
        title: data['title'] ?? '',
        content: data['content'] ?? '',
        checklistItems: data['checklistItems'] != null
            ? (data['checklistItems'] as List)
                .map((e) => ChecklistItem.fromJson(Map<String, dynamic>.from(e)))
                .toList()
            : null,
        tags: data['tags'] != null ? List<String>.from(data['tags']) : const [],
        deletedAt: (data['deletedAt'] as Timestamp?)?.toDate(),
        deviceId: data['deviceId'] ?? '',
        deviceName: data['deviceName'] ?? '',
        updatedAt: (data['updatedAt'] as Timestamp?)?.toDate(),
        revision: data['revision'] ?? 0,
      );

  /// The note this side describes, laid over [note] (which keeps everything
  /// that isn't part of a conflict, such as attachments and folder).
  Note applyTo(Note note, {bool? keepDeleted}) {
    final deleted = keepDeleted ?? isDeleted;
    return note.copyWith(
      title: title,
      content: content,
      checklistItems: checklistItems,
      tags: tags,
      deletedAt: deleted ? (deletedAt ?? DateTime.now()) : null,
      clearDeleted: !deleted,
    );
  }
}

/// What was decided. "Incoming" is the edit that reached the cloud second
/// (the conflict's `local` side); "current" is what the cloud already had.
enum ConflictResolution { keepIncoming, keepCurrent, merged }

/// Two devices changed the same note starting from the same revision.
/// Nothing is lost: both sides are kept here until a person chooses.
class NoteConflict {
  final String id;
  final String noteId;
  final DateTime? detectedAt;
  final int baseRevision;
  final ConflictSide local;
  final ConflictSide remote;
  final bool isOpen;
  final String? resolution;
  final DateTime? resolvedAt;
  final int? resolvedRevision;

  const NoteConflict({
    required this.id,
    required this.noteId,
    required this.baseRevision,
    required this.local,
    required this.remote,
    this.detectedAt,
    this.isOpen = true,
    this.resolution,
    this.resolvedAt,
    this.resolvedRevision,
  });

  factory NoteConflict.fromFirestore(
          Map<String, dynamic> data, String id, String noteId) =>
      NoteConflict(
        id: id,
        noteId: noteId,
        detectedAt: (data['detectedAt'] as Timestamp?)?.toDate(),
        baseRevision: data['baseRevision'] ?? 0,
        local: ConflictSide.fromMap(Map<String, dynamic>.from(data['local'] ?? {})),
        remote: ConflictSide.fromMap(Map<String, dynamic>.from(data['remote'] ?? {})),
        isOpen: (data['status'] ?? 'open') == 'open',
        resolution: data['resolution'],
        resolvedAt: (data['resolvedAt'] as Timestamp?)?.toDate(),
        resolvedRevision: data['resolvedRevision'],
      );
}
