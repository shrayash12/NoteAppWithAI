import 'dart:convert';
import '../models/note.dart';

/// Minimal, non-sensitive view of one note for the home-screen widgets.
/// The note body is never included.
class WidgetNoteEntry {
  const WidgetNoteEntry({
    required this.id,
    required this.title,
    required this.type,
    required this.locked,
    required this.updatedAtMs,
  });

  final String id;
  final String title;
  final String type;
  final bool locked;
  final int updatedAtMs;

  Map<String, Object> toJson() => {
        'id': id,
        'title': title,
        'type': type,
        'locked': locked,
        'updatedAt': updatedAtMs,
      };
}

class WidgetSnapshot {
  const WidgetSnapshot({required this.signedIn, required this.notes});

  static const version = 1;
  static const maxNotes = 3;
  static const maxTitleLength = 60;
  static const lockedTitle = 'Locked note';

  final bool signedIn;
  final List<WidgetNoteEntry> notes;

  String toJsonString() => jsonEncode({
        'v': version,
        'signedIn': signedIn,
        'notes': notes.map((n) => n.toJson()).toList(),
      });
}

String _fallbackTitle(NoteType type) {
  switch (type) {
    case NoteType.voice:
      return 'Voice note';
    case NoteType.photo:
      return 'Photo note';
    case NoteType.drawing:
      return 'Drawing';
    case NoteType.checklist:
      return 'Checklist';
    case NoteType.document:
      return 'Scanned document';
    case NoteType.text:
      return 'Untitled note';
  }
}

String _widgetTitle(Note note) {
  if (note.isLocked) return WidgetSnapshot.lockedTitle;
  final cleaned = note.title.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned.isEmpty) return _fallbackTitle(note.type);
  if (cleaned.length <= WidgetSnapshot.maxTitleLength) return cleaned;
  return '${cleaned.substring(0, WidgetSnapshot.maxTitleLength - 1).trimRight()}…';
}

/// Picks the most recently edited notes. Locked notes keep their slot but
/// carry no title.
WidgetSnapshot buildWidgetSnapshot(
  List<Note> notes, {
  required bool signedIn,
  bool hideTitles = false,
}) {
  if (!signedIn) return const WidgetSnapshot(signedIn: false, notes: []);

  final sorted = [...notes]..sort((a, b) {
      final byUpdated = b.updatedAt.compareTo(a.updatedAt);
      return byUpdated != 0 ? byUpdated : b.createdAt.compareTo(a.createdAt);
    });

  return WidgetSnapshot(
    signedIn: true,
    notes: sorted
        .take(WidgetSnapshot.maxNotes)
        .map((n) => WidgetNoteEntry(
              id: n.id,
              title: hideTitles ? WidgetSnapshot.lockedTitle : _widgetTitle(n),
              type: n.type.name,
              locked: hideTitles || n.isLocked,
              updatedAtMs: n.updatedAt.millisecondsSinceEpoch,
            ))
        .toList(),
  );
}
