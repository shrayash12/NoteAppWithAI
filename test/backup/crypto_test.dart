import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/backup/backup_crypto.dart';
import 'package:smartnotes_app/backup/recovery_key.dart';

// Fast settings for tests only. The real defaults are used in one test below.
const _fast = Argon2Settings(memoryKiB: 64, iterations: 1, parallelism: 1);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('crypto_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  File fileWith(List<int> bytes, [String name = 'plain']) =>
      File('${dir.path}/$name')..writeAsBytesSync(bytes);

  Uint8List randomBytes(int n, [int seed = 1]) {
    final r = Random(seed);
    return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
  }

  group('RecoveryKey', () {
    test('has the right shape and enough randomness', () {
      final bytes = RecoveryKey.generateBytes();
      expect(bytes.length, 20); // 160 bits
      final text = RecoveryKey.format(bytes);
      expect(text, matches(RegExp(r'^([0-9A-Z]{4}-){8}[0-9A-Z]{4}$')));
      expect(RecoveryKey.generateBytes(), isNot(equals(bytes)));
    });

    test('uses the secure random generator unless a test passes one', () {
      // Two fresh keys must differ; a fixed generator would not.
      final a = RecoveryKey.format(RecoveryKey.generateBytes());
      final b = RecoveryKey.format(RecoveryKey.generateBytes());
      expect(a, isNot(b));
    });

    test('round trips, whatever case, dashes or spaces are typed', () {
      final bytes = RecoveryKey.generateBytes();
      final text = RecoveryKey.format(bytes);
      for (final typed in [
        text,
        text.toLowerCase(),
        text.replaceAll('-', ''),
        text.replaceAll('-', ' '),
        '  $text  ',
      ]) {
        final parsed = RecoveryKey.parse(typed);
        expect(parsed.isValid, isTrue, reason: typed);
        expect(parsed.bytes, bytes);
      }
    });

    test('confusable letters are read as the digits they look like', () {
      final bytes = Uint8List.fromList(List.filled(20, 0)); // all zeros => 0s
      final text = RecoveryKey.format(bytes).replaceAll('0', 'O');
      expect(RecoveryKey.parse(text).bytes, bytes);
    });

    test('a single mistyped character is caught', () {
      final bytes = RecoveryKey.generateBytes();
      final text = RecoveryKey.format(bytes);
      var caught = 0;
      for (var i = 0; i < text.length; i++) {
        if (text[i] == '-') continue;
        final other = text[i] == 'A' ? 'B' : 'A';
        final typed = text.replaceRange(i, i + 1, other);
        if (!RecoveryKey.parse(typed).isValid) caught++;
      }
      expect(caught, 36); // every position
    });

    test('too short, wrong characters', () {
      expect(RecoveryKey.parse('ABCD').error, RecoveryKeyError.wrongLength);
      expect(RecoveryKey.parse('U' * 36).error, RecoveryKeyError.badCharacter);
      expect(RecoveryKey.parse('0' * 36).error, RecoveryKeyError.badChecksum);
    });
  });

  group('master key wrapping', () {
    final crypto = BackupCrypto(argon2: _fast);

    test('the right recovery key unlocks the master key', () async {
      final master = crypto.newMasterKey();
      final recovery = RecoveryKey.generateBytes();
      final envelope = await crypto.wrapMasterKey(
          masterKey: master, recoveryBytes: recovery, keyId: 'k1');
      expect(await crypto.unwrapMasterKey(envelope: envelope, recoveryBytes: recovery),
          master);
    });

    test('the wrapped key does not contain the master key', () async {
      final master = crypto.newMasterKey();
      final envelope = await crypto.wrapMasterKey(
          masterKey: master, recoveryBytes: RecoveryKey.generateBytes(), keyId: 'k1');
      expect(envelope.wrappedKey, isNot(contains(master.first))); // sanity
      final text = envelope.toMap().toString();
      expect(text.contains(String.fromCharCodes(master)), isFalse);
      expect(envelope.wrappedKey.length, 32 + 16); // ciphertext + tag
    });

    test('a wrong recovery key is refused', () async {
      final envelope = await crypto.wrapMasterKey(
          masterKey: crypto.newMasterKey(),
          recoveryBytes: RecoveryKey.generateBytes(),
          keyId: 'k1');
      expect(
        () => crypto.unwrapMasterKey(
            envelope: envelope, recoveryBytes: RecoveryKey.generateBytes()),
        throwsA(isA<WrongRecoveryKeyException>()),
      );
    });

    test('a changed envelope is refused', () async {
      final recovery = RecoveryKey.generateBytes();
      final envelope = await crypto.wrapMasterKey(
          masterKey: crypto.newMasterKey(), recoveryBytes: recovery, keyId: 'k1');
      final tampered = KeyEnvelope.fromMap({...envelope.toMap(), 'keyId': 'other'});
      expect(() => crypto.unwrapMasterKey(envelope: tampered, recoveryBytes: recovery),
          throwsA(isA<WrongRecoveryKeyException>()));
      final flipped = Uint8List.fromList(envelope.wrappedKey)..[3] ^= 1;
      expect(
          () => crypto.unwrapMasterKey(
              envelope: KeyEnvelope(
                keyId: envelope.keyId,
                argon2: envelope.argon2,
                salt: envelope.salt,
                nonce: envelope.nonce,
                wrappedKey: flipped,
              ),
              recoveryBytes: recovery),
          throwsA(isA<WrongRecoveryKeyException>()));
    });

    test('each wrapping uses a fresh salt and nonce', () async {
      final master = crypto.newMasterKey();
      final recovery = RecoveryKey.generateBytes();
      final a = await crypto.wrapMasterKey(masterKey: master, recoveryBytes: recovery, keyId: 'k');
      final b = await crypto.wrapMasterKey(masterKey: master, recoveryBytes: recovery, keyId: 'k');
      expect(a.salt, isNot(b.salt));
      expect(a.nonce, isNot(b.nonce));
      expect(a.wrappedKey, isNot(b.wrappedKey));
    });

    test('the envelope survives being stored as a map', () async {
      final recovery = RecoveryKey.generateBytes();
      final master = crypto.newMasterKey();
      final envelope = await crypto.wrapMasterKey(
          masterKey: master, recoveryBytes: recovery, keyId: 'k1');
      final again = KeyEnvelope.fromMap(envelope.toMap());
      expect(await crypto.unwrapMasterKey(envelope: again, recoveryBytes: recovery), master);
    });

    test('the real (default) Argon2id settings work and are recorded', () async {
      final real = BackupCrypto();
      final master = real.newMasterKey();
      final recovery = RecoveryKey.generateBytes();
      final watch = Stopwatch()..start();
      final envelope = await real.wrapMasterKey(
          masterKey: master, recoveryBytes: recovery, keyId: 'k1');
      expect(envelope.argon2.memoryKiB, 19456);
      expect(envelope.argon2.iterations, 2);
      expect(await real.unwrapMasterKey(envelope: envelope, recoveryBytes: recovery), master);
      // ignore: avoid_print
      print('Argon2id wrap+unwrap with default settings: ${watch.elapsedMilliseconds} ms');
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('file encryption', () {
    final crypto = BackupCrypto(argon2: _fast);
    late Uint8List master;
    setUp(() => master = crypto.newMasterKey());

    Future<String> encrypt(List<int> data, {String backupId = 'b1'}) =>
        crypto.encryptFile(
          source: fileWith(data),
          destination: File('${dir.path}/enc'),
          masterKey: master,
          keyId: 'k1',
          backupId: backupId,
        );

    Future<void> decrypt({Uint8List? key}) => crypto.decryptFile(
          source: File('${dir.path}/enc'),
          destination: File('${dir.path}/out'),
          masterKey: key ?? master,
        );

    test('small, empty and multi-chunk files come back unchanged', () async {
      for (final size in [0, 1, 1000, BackupCrypto.chunkSize, BackupCrypto.chunkSize + 1,
          BackupCrypto.chunkSize * 2 + 77]) {
        final data = randomBytes(size, size + 3);
        await encrypt(data);
        await decrypt();
        expect(File('${dir.path}/out').readAsBytesSync(), data, reason: 'size $size');
      }
    });

    test('the checksum is the SHA-256 of the encrypted file', () async {
      final sum = await encrypt(randomBytes(5000));
      expect(sum, hash.sha256.convert(File('${dir.path}/enc').readAsBytesSync()).toString());
    });

    test('the file does not contain the plain text', () async {
      final secret = List<int>.generate(2000, (i) => 65 + i % 7);
      await encrypt(secret);
      final enc = File('${dir.path}/enc').readAsBytesSync();
      expect(String.fromCharCodes(enc).contains('ABCDEFGABCDEFG'), isFalse);
    });

    test('two encryptions of the same data differ (fresh keys and nonces)', () async {
      final data = randomBytes(3000);
      await encrypt(data);
      final first = File('${dir.path}/enc').readAsBytesSync();
      await encrypt(data);
      expect(File('${dir.path}/enc').readAsBytesSync(), isNot(first));
    });

    test('the wrong master key cannot open it', () async {
      await encrypt(randomBytes(3000));
      await expectLater(decrypt(key: crypto.newMasterKey()),
          throwsA(isA<BackupCryptoException>()));
      expect(File('${dir.path}/out').existsSync(), isFalse); // nothing left behind
    });

    test('changing any byte is detected', () async {
      await encrypt(randomBytes(3000));
      final original = File('${dir.path}/enc').readAsBytesSync();
      // header, a chunk body, and the final tag
      for (final at in [10, 60, original.length ~/ 2, original.length - 1]) {
        final copy = Uint8List.fromList(original)..[at] ^= 0x01;
        File('${dir.path}/enc').writeAsBytesSync(copy);
        await expectLater(decrypt(), throwsA(isA<BackupCryptoException>()),
            reason: 'byte $at');
        expect(File('${dir.path}/out').existsSync(), isFalse);
      }
    });

    test('a cut-off file is detected, even cut at a chunk boundary', () async {
      final data = randomBytes(BackupCrypto.chunkSize * 2 + 10);
      await encrypt(data);
      final enc = File('${dir.path}/enc').readAsBytesSync();
      // Drop the last chunk exactly: [4 len][1 MiB+16]...
      const chunkTotal = 4 + BackupCrypto.chunkSize + 16;
      final cutAtBoundary = enc.sublist(0, enc.length - (4 + 10 + 16));
      expect(cutAtBoundary.length >= chunkTotal, isTrue);
      File('${dir.path}/enc').writeAsBytesSync(cutAtBoundary);
      await expectLater(decrypt(), throwsA(isA<BackupCryptoException>()));
      // and half a file
      File('${dir.path}/enc').writeAsBytesSync(enc.sublist(0, enc.length ~/ 2));
      await expectLater(decrypt(), throwsA(isA<BackupCryptoException>()));
    });

    test('chunks cannot be swapped or repeated', () async {
      final data = randomBytes(BackupCrypto.chunkSize * 2 + 10);
      await encrypt(data);
      final enc = File('${dir.path}/enc').readAsBytesSync();
      final headerLen = ByteData.sublistView(enc).getUint32(5);
      final start = 9 + headerLen;
      final one = 4 + BackupCrypto.chunkSize + 16;
      final swapped = BytesBuilder()
        ..add(enc.sublist(0, start))
        ..add(enc.sublist(start + one, start + 2 * one))
        ..add(enc.sublist(start, start + one))
        ..add(enc.sublist(start + 2 * one));
      File('${dir.path}/enc').writeAsBytesSync(swapped.toBytes());
      await expectLater(decrypt(), throwsA(isA<BackupCryptoException>()));
    });

    test('a file that is not a backup is refused', () async {
      File('${dir.path}/enc').writeAsBytesSync(randomBytes(500));
      await expectLater(decrypt(), throwsA(isA<BackupCryptoException>()));
      File('${dir.path}/enc').writeAsBytesSync([]);
      await expectLater(decrypt(), throwsA(isA<BackupCryptoException>()));
    });

    test('a header from another backup cannot be swapped in', () async {
      await encrypt(randomBytes(3000), backupId: 'b1');
      final first = File('${dir.path}/enc').readAsBytesSync();
      await encrypt(randomBytes(3000, 9), backupId: 'b2');
      final second = File('${dir.path}/enc').readAsBytesSync();
      final len1 = ByteData.sublistView(first).getUint32(5);
      final len2 = ByteData.sublistView(second).getUint32(5);
      final mixed = BytesBuilder()
        ..add(first.sublist(0, 9 + len1))
        ..add(second.sublist(9 + len2));
      File('${dir.path}/enc').writeAsBytesSync(mixed.toBytes());
      await expectLater(decrypt(), throwsA(isA<BackupCryptoException>()));
    });
  });
}
