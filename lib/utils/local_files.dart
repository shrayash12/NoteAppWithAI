import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'file_helper.dart' as file_helper;

/// Note attachments (voice, photos, drawings, PDFs) are saved on the phone
/// first and uploaded later. A note holds either the phone path (not uploaded
/// yet) or the cloud link (uploaded); [resolve] turns both into the phone copy.
class LocalFiles {
  static String? _directory;

  /// Call once at startup. Does nothing on web, which has no file system.
  static Future<void> init() async {
    if (kIsWeb) return;
    _directory = (await getApplicationDocumentsDirectory()).path;
  }

  @visibleForTesting
  static set directory(String? path) => _directory = path;

  static bool isRemote(String path) =>
      path.startsWith('http://') || path.startsWith('https://');

  /// File name of a phone path or a cloud link.
  static String nameOf(String path) {
    if (!isRemote(path)) return path.split('/').last;
    // A Firebase link ends in ".../o/photos%2Fname.jpg?alt=media&token=…".
    final segments = Uri.parse(path).pathSegments;
    return segments.isEmpty ? '' : segments.last.split('/').last;
  }

  static String pathFor(String name) => '$_directory/$name';

  /// The phone copy of [stored] if there is one, otherwise [stored] itself.
  ///
  /// Also repairs old phone paths: iOS moves the app's folder on updates, so a
  /// saved absolute path can go stale while the file is still there.
  static String resolve(String stored) {
    if (_directory == null) return stored;
    if (!isRemote(stored) && file_helper.fileExists(stored)) return stored;
    final name = nameOf(stored);
    if (name.isEmpty) return stored;
    final candidate = pathFor(name);
    return file_helper.fileExists(candidate) ? candidate : stored;
  }

  /// Copies a temporary file (camera, scanner) into the app's own folder, so
  /// the system can't clear it before it is uploaded.
  static Future<String> keep(String sourcePath, String name) async {
    final destination = pathFor(name);
    await file_helper.copyFile(sourcePath, destination);
    return destination;
  }
}
