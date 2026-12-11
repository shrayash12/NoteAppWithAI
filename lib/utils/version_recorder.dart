import 'dart:async';
import 'package:flutter/foundation.dart' show debugPrint;
import '../models/note.dart';
import '../models/note_version.dart';
import 'retention_policy.dart';

/// Decides when an editor saves a version of the note it is editing.
///
/// - the first time an existing note is changed, the note as it was before
/// - again after [VersionPolicy.snapshotInterval] of editing, if it changed
/// - when the editor closes, if anything changed
/// - whenever the person asks
///
/// The provider ignores a version that matches the newest one, so asking too
/// often is harmless.
class VersionRecorder {
  VersionRecorder({
    required Note? original,
    required this.capture,
    this.policy = VersionPolicy.standard,
    DateTime Function()? clock,
  })  : _original = original,
        _clock = clock ?? DateTime.now;

  final Future<void> Function(Note note, String reason) capture;
  final VersionPolicy policy;
  final DateTime Function() _clock;
  final Note? _original;

  bool _edited = false;
  bool _originalSaved = false;
  DateTime? _lastCapture;

  /// True once the note was changed in this editing session.
  bool get edited => _edited;

  /// Call after each change, with the note as it is now.

  ///
  /// [current] is only called when a version is actually due, because getting
  /// the note up to date can mean saving it.
  void noteChanged(Note? Function() current) {
    if (!_edited) {
      _edited = true;
      final original = _original;
      if (original != null && !_originalSaved) {
        _originalSaved = true;
        _lastCapture = _clock();
        _save(original, VersionReason.beforeEdit);
      }
    }
    final last = _lastCapture;
    if (last != null && _clock().difference(last) >= policy.snapshotInterval) {
      final note = current();
      if (note != null) {
        _lastCapture = _clock();
        _save(note, VersionReason.periodic);
      }
    } else {
      _lastCapture ??= _clock();
    }
  }

  /// Call when the editor closes.
  void finish(Note? current) {
    if (_edited && current != null) {
      _lastCapture = _clock();
      _save(current, VersionReason.exit);
    }
  }

  /// Call when the person asks to save a version.
  void saveNow(Note current) {
    _lastCapture = _clock();
    _save(current, VersionReason.manual);
  }

  /// A version that can't be saved must never get in the way of editing.
  void _save(Note note, String reason) {
    unawaited(capture(note, reason).catchError(
      (Object e) => debugPrint('Could not save a version: $e'),
    ));
  }
}
