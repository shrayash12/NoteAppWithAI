import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';

/// The backup could not be opened: the key is wrong, or the file was damaged
/// or changed. Deliberately says no more than that.
class BackupCryptoException implements Exception {
  final String message;
  const BackupCryptoException(this.message);
  @override
  String toString() => 'BackupCryptoException: $message';
}

/// The recovery key did not unlock the saved key.
class WrongRecoveryKeyException extends BackupCryptoException {
  const WrongRecoveryKeyException() : super('The recovery key is not correct.');
}

/// Cost settings for turning a recovery key into a wrapping key. They are
/// saved with the wrapped key, so they can be raised later without breaking
/// keys that already exist.
class Argon2Settings {
  final int memoryKiB;
  final int iterations;
  final int parallelism;
  const Argon2Settings({
    this.memoryKiB = 19456, // 19 MiB, the lowest OWASP recommends for Argon2id
    this.iterations = 2,
    this.parallelism = 1,
  });
}

/// The master key, locked with the recovery key. Safe to store in the cloud:
/// without the recovery key it is only random-looking bytes.
class KeyEnvelope {
  static const currentVersion = 1;

  final int version;

  /// Names the master key, so backups say which key opens them.
  final String keyId;
  final String kdf;
  final Argon2Settings argon2;
  final Uint8List salt;
  final Uint8List nonce;

  /// The master key, encrypted, with its authentication tag at the end.
  final Uint8List wrappedKey;

  KeyEnvelope({
    this.version = currentVersion,
    required this.keyId,
    this.kdf = 'argon2id',
    required this.argon2,
    required this.salt,
    required this.nonce,
    required this.wrappedKey,
  });

  Map<String, dynamic> toMap() => {
        'version': version,
        'keyId': keyId,
        'kdf': kdf,
        'memoryKiB': argon2.memoryKiB,
        'iterations': argon2.iterations,
        'parallelism': argon2.parallelism,
        'salt': base64Encode(salt),
        'nonce': base64Encode(nonce),
        'wrappedKey': base64Encode(wrappedKey),
      };

  factory KeyEnvelope.fromMap(Map<String, dynamic> map) {
    try {
      return KeyEnvelope(
        version: map['version'] as int,
        keyId: map['keyId'] as String,
        kdf: map['kdf'] as String,
        argon2: Argon2Settings(
          memoryKiB: map['memoryKiB'] as int,
          iterations: map['iterations'] as int,
          parallelism: map['parallelism'] as int,
        ),
        salt: base64Decode(map['salt'] as String),
        nonce: base64Decode(map['nonce'] as String),
        wrappedKey: base64Decode(map['wrappedKey'] as String),
      );
    } catch (_) {
      throw const BackupCryptoException('The saved key is damaged.');
    }
  }
}

/// All encryption for backups. Uses the audited `cryptography` package; there
/// is no hand-written cipher here.
///
/// Design:
///  - One random 256-bit **master key** per account, kept in the phone's secure
///    storage (Keychain / Keystore).
///  - A **recovery key** (see [RecoveryKey]) locks a copy of the master key
///    (Argon2id → AES-256-GCM). That locked copy is what the cloud holds.
///  - Each backup has its own random **data key**, locked with the master key.
///    The backup file is AES-256-GCM in numbered chunks.
class BackupCrypto {
  BackupCrypto({
    Argon2Settings? argon2,
    Random? random,
  })  : _argon2 = argon2 ?? const Argon2Settings(),
        _random = random ?? Random.secure();

  final Argon2Settings _argon2;
  final Random _random;
  static final _gcm = AesGcm.with256bits();

  static const _magic = [0x53, 0x4e, 0x42, 0x4b]; // "SNBK"
  static const fileVersion = 1;

  /// Bytes of plain data per encrypted chunk.
  static const chunkSize = 1024 * 1024;
  static const _tagLength = 16;

  Uint8List _randomBytes(int length) =>
      Uint8List.fromList(List<int>.generate(length, (_) => _random.nextInt(256)));

  /// A new random 256-bit key.
  Uint8List newMasterKey() => _randomBytes(32);

  String newKeyId() => base64UrlEncode(_randomBytes(9));

  // ── Master key <-> recovery key ──────────────────────────────────────────

  Future<SecretKey> _recoveryWrappingKey(
      Uint8List recoveryBytes, Argon2Settings settings, Uint8List salt) {
    final kdf = Argon2id(
      memory: settings.memoryKiB,
      parallelism: settings.parallelism,
      iterations: settings.iterations,
      hashLength: 32,
    );
    return kdf.deriveKey(secretKey: SecretKey(recoveryBytes), nonce: salt);
  }

  List<int> _wrapAad(String keyId) => utf8.encode('smartnotes-master-key-v1|$keyId');

  /// Locks [masterKey] with the recovery key.
  Future<KeyEnvelope> wrapMasterKey({
    required Uint8List masterKey,
    required Uint8List recoveryBytes,
    required String keyId,
  }) async {
    final salt = _randomBytes(16);
    final nonce = _randomBytes(12);
    final wrapping = await _recoveryWrappingKey(recoveryBytes, _argon2, salt);
    final box = await _gcm.encrypt(
      masterKey,
      secretKey: wrapping,
      nonce: nonce,
      aad: _wrapAad(keyId),
    );
    return KeyEnvelope(
      keyId: keyId,
      argon2: _argon2,
      salt: salt,
      nonce: nonce,
      wrappedKey: Uint8List.fromList([...box.cipherText, ...box.mac.bytes]),
    );
  }

  /// Opens [envelope] with the recovery key. Throws
  /// [WrongRecoveryKeyException] if the key is wrong.
  Future<Uint8List> unwrapMasterKey({
    required KeyEnvelope envelope,
    required Uint8List recoveryBytes,
  }) async {
    if (envelope.version != KeyEnvelope.currentVersion ||
        envelope.kdf != 'argon2id' ||
        envelope.wrappedKey.length <= _tagLength) {
      throw const BackupCryptoException('This saved key is not supported.');
    }
    final wrapping =
        await _recoveryWrappingKey(recoveryBytes, envelope.argon2, envelope.salt);
    final split = envelope.wrappedKey.length - _tagLength;
    try {
      final clear = await _gcm.decrypt(
        SecretBox(
          envelope.wrappedKey.sublist(0, split),
          nonce: envelope.nonce,
          mac: Mac(envelope.wrappedKey.sublist(split)),
        ),
        secretKey: wrapping,
        aad: _wrapAad(envelope.keyId),
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw const WrongRecoveryKeyException();
    }
  }

  // ── Backup files ─────────────────────────────────────────────────────────

  /// Chunk n uses nonce n. That is safe because every backup has its own
  /// random data key, so no key ever sees the same nonce twice.
  static Uint8List _chunkNonce(int index) {
    final nonce = Uint8List(12);
    ByteData.sublistView(nonce).setUint64(4, index);
    return nonce;
  }

  /// Ties each chunk to its place and to the file's header, so chunks can't be
  /// moved, repeated, dropped or cut off without the check failing.
  static List<int> _chunkAad(List<int> headerDigest, int index, bool isLast) {
    final aad = BytesBuilder()..add(headerDigest);
    final tail = ByteData(9)
      ..setUint64(0, index)
      ..setUint8(8, isLast ? 1 : 0);
    aad.add(tail.buffer.asUint8List());
    return aad.toBytes();
  }

  /// Encrypts [source] into [destination].
  ///
  /// Returns the SHA-256 of the encrypted file, which is saved with the backup
  /// to catch damage in storage or transit.
  Future<String> encryptFile({
    required File source,
    required File destination,
    required Uint8List masterKey,
    required String keyId,
    required String backupId,
  }) async {
    final dataKey = newMasterKey();
    final dekNonce = _randomBytes(12);
    final wrappedDek = await _gcm.encrypt(
      dataKey,
      secretKey: SecretKey(masterKey),
      nonce: dekNonce,
      aad: utf8.encode('smartnotes-data-key-v1|$keyId|$backupId'),
    );
    final header = utf8.encode(jsonEncode({
      'v': fileVersion,
      'keyId': keyId,
      'backupId': backupId,
      'chunk': chunkSize,
      'dekNonce': base64Encode(dekNonce),
      'dek': base64Encode([...wrappedDek.cipherText, ...wrappedDek.mac.bytes]),
    }));
    final headerDigest = hash.sha256.convert(header).bytes;

    final out = await destination.open(mode: FileMode.write);
    final input = await source.open();
    final sink = _DigestSink();
    final fileHash = hash.sha256.startChunkedConversion(sink);
    Future<void> emit(List<int> bytes) async {
      fileHash.add(bytes);
      await out.writeFrom(bytes);
    }

    try {
      final lead = BytesBuilder()
        ..add(_magic)
        ..addByte(fileVersion)
        ..add((ByteData(4)..setUint32(0, header.length)).buffer.asUint8List())
        ..add(header);
      await emit(lead.toBytes());

      final length = await input.length();
      var index = 0, offset = 0;
      do {
        final take = min(chunkSize, length - offset);
        final isLast = offset + take >= length;
        final clear = take == 0 ? Uint8List(0) : await input.read(take);
        offset += take;
        final box = await _gcm.encrypt(
          clear,
          secretKey: SecretKey(dataKey),
          nonce: _chunkNonce(index),
          aad: _chunkAad(headerDigest, index, isLast),
        );
        final body = BytesBuilder()
          ..add((ByteData(4)..setUint32(0, box.cipherText.length)).buffer.asUint8List())
          ..add(box.cipherText)
          ..add(box.mac.bytes);
        await emit(body.toBytes());
        index++;
        if (isLast) break;
      } while (true);
      await out.flush();
    } finally {
      await input.close();
      await out.close();
    }
    fileHash.close();
    return sink.digest!.toString();
  }

  /// Decrypts [source] into [destination]. Throws [BackupCryptoException] if
  /// anything was changed, cut off, or the key is wrong. [destination] is
  /// removed on failure, so no half-read data is left behind.
  Future<void> decryptFile({
    required File source,
    required File destination,
    required Uint8List masterKey,
  }) async {
    final input = await source.open();
    RandomAccessFile? out;
    try {
      final total = await input.length();
      Future<Uint8List> readExactly(int n) async {
        final bytes = await input.read(n);
        if (bytes.length != n) {
          throw const BackupCryptoException('The backup is incomplete.');
        }
        return bytes;
      }

      final magic = await readExactly(4);
      if (!_sameBytes(magic, _magic)) {
        throw const BackupCryptoException('This is not a SmartNotes backup.');
      }
      final version = (await readExactly(1))[0];
      if (version != fileVersion) {
        throw const BackupCryptoException('This backup is from a newer version.');
      }
      final headerLength = ByteData.sublistView(await readExactly(4)).getUint32(0);
      if (headerLength > 64 * 1024) {
        throw const BackupCryptoException('The backup is damaged.');
      }
      final header = await readExactly(headerLength);
      final headerDigest = hash.sha256.convert(header).bytes;
      final Map<String, dynamic> meta;
      try {
        meta = jsonDecode(utf8.decode(header)) as Map<String, dynamic>;
      } catch (_) {
        throw const BackupCryptoException('The backup is damaged.');
      }
      final keyId = meta['keyId'] as String;
      final backupId = meta['backupId'] as String;
      final chunk = meta['chunk'] as int;
      if (chunk <= 0 || chunk > 16 * 1024 * 1024) {
        throw const BackupCryptoException('The backup is damaged.');
      }
      final dek = base64Decode(meta['dek'] as String);
      final Uint8List dataKey;
      try {
        dataKey = Uint8List.fromList(await _gcm.decrypt(
          SecretBox(
            dek.sublist(0, dek.length - _tagLength),
            nonce: base64Decode(meta['dekNonce'] as String),
            mac: Mac(dek.sublist(dek.length - _tagLength)),
          ),
          secretKey: SecretKey(masterKey),
          aad: utf8.encode('smartnotes-data-key-v1|$keyId|$backupId'),
        ));
      } on SecretBoxAuthenticationError {
        throw const BackupCryptoException(
            'This backup cannot be opened with the key on this phone.');
      }

      out = await destination.open(mode: FileMode.write);
      var index = 0;
      while (true) {
        final length = ByteData.sublistView(await readExactly(4)).getUint32(0);
        if (length > chunk) {
          throw const BackupCryptoException('The backup is damaged.');
        }
        final cipher = await readExactly(length);
        final mac = await readExactly(_tagLength);
        final isLast = await input.position() >= total;
        try {
          final clear = await _gcm.decrypt(
            SecretBox(cipher, nonce: _chunkNonce(index), mac: Mac(mac)),
            secretKey: SecretKey(dataKey),
            aad: _chunkAad(headerDigest, index, isLast),
          );
          await out.writeFrom(clear);
        } on SecretBoxAuthenticationError {
          throw const BackupCryptoException('The backup is damaged or was changed.');
        }
        index++;
        if (isLast) break;
      }
      await out.flush();
    } catch (_) {
      await out?.close();
      out = null;
      if (await destination.exists()) await destination.delete();
      rethrow;
    } finally {
      await input.close();
      await out?.close();
    }
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

class _DigestSink implements Sink<hash.Digest> {
  hash.Digest? digest;
  @override
  void add(hash.Digest data) => digest = data;
  @override
  void close() {}
}
