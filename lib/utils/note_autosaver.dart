import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show debugPrint;
import '../models/note.dart';

/// Saves a note while it is being edited, so there is no Save button.
///
/// Call [schedule] after any change and [flush] when the editor closes or the
/// app goes to the background.
class NoteAutosaver {
  NoteAutosaver({
    required Note? initial,
    required this.draft,
    required this.create,
    required this.update,
    required this.delete,
    this.delay = const Duration(milliseconds: 600),
  })  : _saved = initial,
        _isNew = initial == null;

  /// The note as the editor shows it now, or null if there is nothing to keep
  /// (a new note that is still empty). Gets the last saved version.
  final Note? Function(Note? saved) draft;
  final Future<void> Function(Note) create;
  final Future<void> Function(Note) update;
  final Future<void> Function(String id) delete;
  final Duration delay;

  final bool _isNew;
  Note? _saved;
  Timer? _timer;
  bool _hasChanged = false;

  /// The note as last saved, or null if nothing has been saved yet.
  Note? get saved => _saved;

  /// True once something was written.
  bool get hasChanged => _hasChanged;

  /// True if this editing session created the note.
  bool get createdNote => _isNew && _saved != null;

  void schedule() {
    _timer?.cancel();
    _timer = Timer(delay, flush);
  }

  void flush() {
    _timer?.cancel();
    final next = draft(_saved);
    final last = _saved;
    if (next == null) {
      // A new note that was typed and then cleared again.
      if (_isNew && last != null) {
        _saved = null;
        _hasChanged = false;
        _write(delete(last.id));
      }
      return;
    }
    if (last != null && _sameContent(last, next)) return;
    _saved = next;
    _hasChanged = true;
    _write(last == null ? create(next) : update(next));
  }

  void dispose() => _timer?.cancel();

  static bool _sameContent(Note a, Note b) =>
      jsonEncode(a.toJson()..remove('updatedAt')) ==
      jsonEncode(b.toJson()..remove('updatedAt'));

  static void _write(Future<void> write) {
    unawaited(write.catchError((Object e) => debugPrint('Autosave failed: $e')));
  }
}
