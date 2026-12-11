import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

/// Why a typed recovery key was not accepted.
enum RecoveryKeyError { wrongLength, badCharacter, badChecksum }

class RecoveryKeyResult {
  /// The 20 secret bytes, if the key was valid.
  final Uint8List? bytes;
  final RecoveryKeyError? error;
  const RecoveryKeyResult.ok(Uint8List this.bytes) : error = null;
  const RecoveryKeyResult.error(RecoveryKeyError this.error) : bytes = null;
  bool get isValid => bytes != null;
}

/// The recovery key a person writes down.
///
/// 160 random bits from the operating system's secure random generator, shown
/// as 32 characters plus a 4 character check, in groups of four:
/// `XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-CCCC`.
///
/// The alphabet leaves out letters that look alike (I, L, O, U), and the check
/// catches typing mistakes before any decryption is attempted. The key is
/// never stored or sent anywhere by the app.
class RecoveryKey {
  RecoveryKey._();

  static const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const byteLength = 20;
  static const _checkDomain = 'smartnotes-recovery-key-v1';

  /// 20 new random bytes. Pass [random] only in tests.
  static Uint8List generateBytes([Random? random]) {
    final rng = random ?? Random.secure();
    return Uint8List.fromList(
        List<int>.generate(byteLength, (_) => rng.nextInt(256)));
  }

  /// The text to show for [bytes].
  static String format(Uint8List bytes) {
    assert(bytes.length == byteLength);
    final body = _encode(bytes);
    final text = body + _check(bytes);
    return [
      for (var i = 0; i < text.length; i += 4) text.substring(i, i + 4),
    ].join('-');
  }

  /// Reads what a person typed: any case, with or without dashes or spaces.
  static RecoveryKeyResult parse(String input) {
    final cleaned = input
        .toUpperCase()
        .replaceAll(RegExp(r'[\s\-]'), '')
        .replaceAll('O', '0')
        .replaceAll('I', '1')
        .replaceAll('L', '1');
    if (cleaned.length != 36) {
      return const RecoveryKeyResult.error(RecoveryKeyError.wrongLength);
    }
    if (cleaned.split('').any((c) => !_alphabet.contains(c))) {
      return const RecoveryKeyResult.error(RecoveryKeyError.badCharacter);
    }
    final bytes = _decode(cleaned.substring(0, 32));
    if (_check(bytes) != cleaned.substring(32)) {
      return const RecoveryKeyResult.error(RecoveryKeyError.badChecksum);
    }
    return RecoveryKeyResult.ok(bytes);
  }

  static String _check(Uint8List bytes) {
    final digest =
        sha256.convert([...utf8.encode(_checkDomain), ...bytes]).bytes;
    // The first 20 bits, as four characters.
    final bits = (digest[0] << 12) | (digest[1] << 4) | (digest[2] >> 4);
    return [
      for (var shift = 15; shift >= 0; shift -= 5) _alphabet[(bits >> shift) & 31],
    ].join();
  }

  static String _encode(Uint8List bytes) {
    final out = StringBuffer();
    var buffer = 0, bits = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | b;
      bits += 8;
      while (bits >= 5) {
        out.write(_alphabet[(buffer >> (bits - 5)) & 31]);
        bits -= 5;
      }
      buffer &= (1 << bits) - 1;
    }
    return out.toString(); // 160 bits is exactly 32 characters
  }

  static Uint8List _decode(String text) {
    final out = <int>[];
    var buffer = 0, bits = 0;
    for (final c in text.split('')) {
      buffer = (buffer << 5) | _alphabet.indexOf(c);
      bits += 5;
      if (bits >= 8) {
        out.add((buffer >> (bits - 8)) & 255);
        bits -= 8;
        buffer &= (1 << bits) - 1;
      }
    }
    return Uint8List.fromList(out);
  }
}
