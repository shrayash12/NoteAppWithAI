import 'dart:async';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import '../models/note.dart';

/// One phone file that still has to be uploaded.
class PendingUpload {
  final String noteId;

  /// The value stored in the note.
  final String storedPath;

  /// Where the file is on this phone.
  final String filePath;

  /// Note fields that point at this file.
  final List<String> fields;
  final String storagePath;
  final String contentType;

  const PendingUpload({
    required this.noteId,
    required this.storedPath,
    required this.filePath,
    required this.fields,
    required this.storagePath,
    required this.contentType,
  });
}

Map<String, String?> attachmentsOf(Note note) => {
      'voicePath': note.voicePath,
      'imagePath': note.imagePath,
      'originalImagePath': note.originalImagePath,
      'pdfPath': note.pdfPath,
    };

bool _isRemote(String path) =>
    path.startsWith('http://') || path.startsWith('https://');

String _contentType(String name) {
  switch (name.split('.').last.toLowerCase()) {
    case 'm4a':
      return 'audio/mp4';
    case 'png':
      return 'image/png';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'pdf':
      return 'application/pdf';
    default:
      return 'application/octet-stream';
  }
}

String _folder(Note note, String field) {
  if (field == 'voicePath') return 'voice_notes';
  if (field == 'pdfPath') return 'pdfs';
  return note.type == NoteType.drawing ? 'drawings' : 'photos';
}

/// Files on this phone that the notes still point at by phone path.
///
/// A path from another phone doesn't exist here and is skipped. One file used
/// by two fields is uploaded once: uploading it twice would break the first
/// link.
List<PendingUpload> pendingUploads(
  Iterable<Note> notes, {
  required String Function(String) resolve,
  required bool Function(String) exists,
}) {
  final pending = <PendingUpload>[];
  for (final note in notes) {
    final byPath = <String, List<String>>{};
    attachmentsOf(note).forEach((field, path) {
      if (path == null || path.isEmpty || _isRemote(path)) return;
      byPath.putIfAbsent(path, () => []).add(field);
    });
    byPath.forEach((storedPath, fields) {
      final filePath = resolve(storedPath);
      if (!exists(filePath)) return;
      final name = filePath.split('/').last;
      pending.add(PendingUpload(
        noteId: note.id,
        storedPath: storedPath,
        filePath: filePath,
        fields: fields,
        storagePath: '${_folder(note, fields.first)}/$name',
        contentType: _contentType(name),
      ));
    });
  }
  return pending;
}

/// Cloud files with no copy on this phone yet.
Set<String> missingDownloads(
  Iterable<Note> notes, {
  required String Function(String) resolve,
}) =>
    {
      for (final note in notes)
        for (final path in attachmentsOf(note).values)
          if (path != null && _isRemote(path) && _isRemote(resolve(path))) path,
    };

/// Uploads files saved on the phone once the internet allows it, and downloads
/// cloud files so they can be opened offline.
///
/// There is no queue to lose: what is left to do is read from the notes, so it
/// survives restarts. It tries again every 30 seconds and when the app comes
/// back to the front.
class AttachmentSyncService {
  AttachmentSyncService({
    required this.notes,
    required this.resolve,
    required this.exists,
    required this.upload,
    required this.apply,
    required this.download,
    this.afterSync,
  });

  final List<Note> Function() notes;
  final String Function(String) resolve;
  final bool Function(String) exists;

  /// Uploads a file and returns its link.
  final Future<String> Function(PendingUpload) upload;

  /// Saves the link into the note.
  final void Function(PendingUpload, String url) apply;
  final Future<void> Function(String url) download;

  /// Runs after each pass, for other work that waits for internet.
  final Future<void> Function()? afterSync;

  // Links already made, by phone path. The note may not show the new link yet,
  // and uploading the same file again would break the first link.
  final _links = <String, String>{};

  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  bool _running = false;
  bool _runAgain = false;
  bool _stopped = false;

  void start() {
    _timer ??= Timer.periodic(const Duration(seconds: 30), (_) => syncNow());
    _lifecycle ??= AppLifecycleListener(onResume: syncNow);
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _lifecycle?.dispose();
    _timer = null;
    _lifecycle = null;
  }

  Future<void> syncNow() async {
    if (_stopped) return;
    if (_running) {
      _runAgain = true;
      return;
    }
    _running = true;
    try {
      do {
        _runAgain = false;
        await _syncOnce();
        await afterSync?.call();
      } while (_runAgain && !_stopped);
    } finally {
      _running = false;
    }
  }

  Future<void> _syncOnce() async {
    for (final item in pendingUploads(notes(), resolve: resolve, exists: exists)) {
      if (_stopped) return;
      try {
        final url = _links[item.storedPath] ??= await upload(item);
        if (_stopped) return;
        apply(item, url);
      } catch (e) {
        debugPrint('Upload of ${item.storagePath} will be retried: $e');
      }
    }
    for (final url in missingDownloads(notes(), resolve: resolve)) {
      if (_stopped) return;
      try {
        await download(url);
      } catch (e) {
        debugPrint('Download will be retried: $e');
      }
    }
  }
}
