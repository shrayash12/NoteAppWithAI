import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as hash;

/// The backup's contents are damaged or not what they claim to be.
class BackupFormatException implements Exception {
  final String message;
  const BackupFormatException(this.message);
  @override
  String toString() => 'BackupFormatException: $message';
}

class ContainerEntry {
  final String name;
  final int offset;
  final int length;
  final String sha256;
  const ContainerEntry(this.name, this.offset, this.length, this.sha256);

  Map<String, dynamic> toMap() =>
      {'name': name, 'offset': offset, 'length': length, 'sha256': sha256};
}

/// Everything that goes into one backup, in one file, before it is encrypted:
/// a list of named entries (notes, versions, settings, attachment files) and
/// at the end a manifest that lists them with a SHA-256 for each.
///
///     [entry bytes ...][manifest JSON][u32 manifest length]["SNCM"]
class ContainerWriter {
  ContainerWriter(this._file, {required this.formatVersion});

  static const formatVersionCurrent = 1;
  static const _end = [0x53, 0x4e, 0x43, 0x4d]; // "SNCM"

  final File _file;
  final int formatVersion;
  final List<ContainerEntry> _entries = [];
  late final RandomAccessFile _out = _file.openSync(mode: FileMode.write);
  int _position = 0;
  bool _closed = false;

  List<ContainerEntry> get entries => List.unmodifiable(_entries);

  void addBytes(String name, List<int> bytes) {
    _check(name);
    _out.writeFromSync(bytes);
    _entries.add(ContainerEntry(
        name, _position, bytes.length, hash.sha256.convert(bytes).toString()));
    _position += bytes.length;
  }

  void addJson(String name, Object json) =>
      addBytes(name, utf8.encode(jsonEncode(json)));

  void _check(String name) {
    if (_closed) throw StateError('closed');
    if (name.isEmpty || name.contains('..') || name.startsWith('/')) {
      throw ArgumentError('bad entry name');
    }
    if (_entries.any((e) => e.name == name)) throw ArgumentError('duplicate entry');
  }

  /// Writes the manifest. [info] is stored in it (counts, versions, dates).
  void close(Map<String, dynamic> info) {
    if (_closed) return;
    _closed = true;
    final manifest = utf8.encode(jsonEncode({
      'formatVersion': formatVersion,
      ...info,
      'entries': _entries.map((e) => e.toMap()).toList(),
    }));
    _out.writeFromSync(manifest);
    _out.writeFromSync((ByteData(4)..setUint32(0, manifest.length)).buffer.asUint8List());
    _out.writeFromSync(_end);
    _out.flushSync();
    _out.closeSync();
  }

  /// Gives up, leaving nothing behind.
  void abort() {
    if (!_closed) {
      _closed = true;
      _out.closeSync();
    }
    if (_file.existsSync()) _file.deleteSync();
  }
}

/// Reads a container that was already decrypted. Every entry is checked
/// against its SHA-256 before it is handed out.
class ContainerReader {
  ContainerReader._(this._file, this.info, this._entries);

  final File _file;

  /// The manifest, without the entry list.
  final Map<String, dynamic> info;
  final Map<String, ContainerEntry> _entries;

  /// The newest format this version of the app understands.
  static const supportedFormat = ContainerWriter.formatVersionCurrent;

  static ContainerReader open(File file) {
    final raf = file.openSync();
    try {
      final size = raf.lengthSync();
      if (size < 8) throw const BackupFormatException('The backup is empty.');
      raf.setPositionSync(size - 8);
      final tail = raf.readSync(8);
      if (!_same(tail.sublist(4), ContainerWriter._end)) {
        throw const BackupFormatException('The backup is damaged.');
      }
      final manifestLength = ByteData.sublistView(tail).getUint32(0);
      if (manifestLength > size - 8) {
        throw const BackupFormatException('The backup is damaged.');
      }
      raf.setPositionSync(size - 8 - manifestLength);
      final Map<String, dynamic> manifest;
      try {
        manifest = jsonDecode(utf8.decode(raf.readSync(manifestLength)))
            as Map<String, dynamic>;
      } catch (_) {
        throw const BackupFormatException('The backup is damaged.');
      }
      final format = manifest['formatVersion'];
      if (format is! int || format > supportedFormat || format < 1) {
        throw const BackupFormatException(
            'This backup was made by a newer version of SmartNotes. Update the app to restore it.');
      }
      final dataEnd = size - 8 - manifestLength;
      final entries = <String, ContainerEntry>{};
      for (final raw in (manifest['entries'] as List)) {
        final m = raw as Map<String, dynamic>;
        final entry = ContainerEntry(
            m['name'] as String, m['offset'] as int, m['length'] as int, m['sha256'] as String);
        final okName = entry.name.isNotEmpty &&
            !entry.name.contains('..') &&
            !entry.name.startsWith('/');
        if (!okName ||
            entry.offset < 0 ||
            entry.length < 0 ||
            entry.offset + entry.length > dataEnd ||
            entries.containsKey(entry.name)) {
          throw const BackupFormatException('The backup is damaged.');
        }
        entries[entry.name] = entry;
      }
      final info = Map<String, dynamic>.from(manifest)
        ..remove('entries');
      return ContainerReader._(file, info, entries);
    } on BackupFormatException {
      rethrow;
    } catch (_) {
      throw const BackupFormatException('The backup is damaged.');
    } finally {
      raf.closeSync();
    }
  }

  Iterable<String> get names => _entries.keys;
  bool has(String name) => _entries.containsKey(name);

  /// The bytes of an entry, after checking them.
  Uint8List read(String name) {
    final entry = _entries[name];
    if (entry == null) throw BackupFormatException('"$name" is missing from the backup.');
    final raf = _file.openSync();
    try {
      raf.setPositionSync(entry.offset);
      final bytes = raf.readSync(entry.length);
      if (bytes.length != entry.length ||
          hash.sha256.convert(bytes).toString() != entry.sha256) {
        throw BackupFormatException('"$name" in the backup is damaged.');
      }
      return bytes;
    } finally {
      raf.closeSync();
    }
  }

  Object readJson(String name) {
    try {
      return jsonDecode(utf8.decode(read(name))) as Object;
    } on BackupFormatException {
      rethrow;
    } catch (_) {
      throw BackupFormatException('"$name" in the backup is not readable.');
    }
  }

  /// Checks every entry. Used before anything is restored.
  void verifyAll() {
    for (final name in _entries.keys) {
      read(name);
    }
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
