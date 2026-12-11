import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'note.dart';

/// What makes two versions of a note "the same": title, text and checklist.
/// Tags, folder and the like are not part of a version's content.
String noteFingerprint(Note note) => jsonEncode([
      note.title,
      note.content,
      note.checklistItems?.map((e) => e.toJson()).toList(),
    ]);

/// Why a version was saved.
class VersionReason {
  static const beforeEdit = 'before_edit';
  static const periodic = 'periodic';
  static const exit = 'exit';
  static const manual = 'manual';
  static const beforeRestore = 'before_restore';

  /// A copy kept when a conflict between two devices was resolved.
  static const conflict = 'conflict';

  /// A copy kept when a backup was restored over, or next to, a newer note.
  static const backup = 'backup';
}

/// A saved copy of a note's title, text and checklist at one moment.
///
/// Versions belong to one note of one account: they are stored under that
/// note, so signing in as someone else can never show them. Attachments are
/// not copied; a version only holds what can be edited as text.
class NoteVersion {
  final String id;
  final String noteId;
  final String title;
  final String content;
  final List<ChecklistItem>? checklistItems;
  final List<String> tags;
  final DateTime createdAt;

  /// The kind of device that saved it, for example "iOS" or "Android".
  final String deviceName;

  /// The note's revision number when this was saved.
  final int revision;
  final String reason;

  const NoteVersion({
    required this.id,
    required this.noteId,
    required this.title,
    required this.content,
    required this.createdAt,
    this.checklistItems,
    this.tags = const [],
    this.deviceName = '',
    this.revision = 0,
    this.reason = VersionReason.periodic,
  });

  factory NoteVersion.fromNote(
    Note note, {
    required String id,
    required String deviceName,
    required String reason,
    DateTime? now,
  }) =>
      NoteVersion(
        id: id,
        noteId: note.id,
        title: note.title,
        content: note.content,
        checklistItems: note.checklistItems,
        tags: note.tags,
        createdAt: now ?? DateTime.now(),
        deviceName: deviceName,
        revision: note.revision,
        reason: reason,
      );

  String get fingerprint => jsonEncode([
        title,
        content,
        checklistItems?.map((e) => e.toJson()).toList(),
      ]);

  /// The note with this version's text put back. Folder, pin, attachments and
  /// the rest stay as they are on [note].
  Note applyTo(Note note) => note.copyWith(
        title: title,
        content: content,
        checklistItems: checklistItems,
        tags: tags,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'noteId': noteId,
        'title': title,
        'content': content,
        'checklistItems': checklistItems?.map((e) => e.toJson()).toList(),
        'tags': tags,
        'createdAt': createdAt.toIso8601String(),
        'deviceName': deviceName,
        'revision': revision,
        'reason': reason,
      };

  factory NoteVersion.fromJson(Map<String, dynamic> json) => NoteVersion(
        id: json['id'],
        noteId: json['noteId'],
        title: json['title'] ?? '',
        content: json['content'] ?? '',
        checklistItems: json['checklistItems'] != null
            ? (json['checklistItems'] as List)
                .map((e) => ChecklistItem.fromJson(Map<String, dynamic>.from(e)))
                .toList()
            : null,
        tags: json['tags'] != null ? List<String>.from(json['tags']) : const [],
        createdAt: DateTime.parse(json['createdAt']),
        deviceName: json['deviceName'] ?? '',
        revision: json['revision'] ?? 0,
        reason: json['reason'] ?? VersionReason.periodic,
      );

  Map<String, dynamic> toFirestore() => {
        'title': title,
        'content': content,
        'checklistItems': checklistItems?.map((e) => e.toJson()).toList(),
        'tags': tags,
        'createdAt': Timestamp.fromDate(createdAt),
        'deviceName': deviceName,
        'revision': revision,
        'reason': reason,
      };

  factory NoteVersion.fromFirestore(
    Map<String, dynamic> data,
    String id,
    String noteId,
  ) =>
      NoteVersion(
        id: id,
        noteId: noteId,
        title: data['title'] ?? '',
        content: data['content'] ?? '',
        checklistItems: data['checklistItems'] != null
            ? (data['checklistItems'] as List)
                .map((e) => ChecklistItem.fromJson(Map<String, dynamic>.from(e)))
                .toList()
            : null,
        tags: data['tags'] != null ? List<String>.from(data['tags']) : const [],
        createdAt: (data['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
        deviceName: data['deviceName'] ?? '',
        revision: data['revision'] ?? 0,
        reason: data['reason'] ?? VersionReason.periodic,
      );
}
