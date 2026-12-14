import 'dart:math';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

/// The answer to a PIN attempt. [wait] is above zero when too many wrong
/// attempts have been made and the next one isn't accepted yet.
class PinResult {
  final bool ok;
  final Duration wait;
  const PinResult(this.ok, [this.wait = Duration.zero]);
}

/// The PIN shared by Note Lock and App Lock, and the phone's own biometrics.
class AppLockService {
  static const _storage = FlutterSecureStorage();
  static final _localAuth = LocalAuthentication();
  static const _pinKey = 'app_lock_pin';
  static const _failsKey = 'app_lock_failed_attempts';
  static const _untilKey = 'app_lock_wait_until';

  /// True while a system unlock prompt is on screen. The app looks inactive
  /// then, which must not count as leaving it.
  static bool authenticating = false;

  static Future<bool> hasPinSet() async =>
      await _storage.read(key: _pinKey) != null;

  static Future<void> savePin(String pin) async {
    await _resetAttempts();
    await _storage.write(key: _pinKey, value: pin);
  }

  static Future<void> clearPin() async {
    await _resetAttempts();
    await _storage.delete(key: _pinKey);
  }

  static Future<void> _resetAttempts() async {
    await _storage.delete(key: _failsKey);
    await _storage.delete(key: _untilKey);
  }

  /// Four wrong PINs are free; after that each one costs a longer wait,
  /// from 30 seconds up to 5 minutes.
  static Duration waitAfter(int failures) => failures < 5
      ? Duration.zero
      : Duration(seconds: min(30 << min(failures - 5, 4), 300));

  static Future<PinResult> tryPin(String pin, {DateTime? now}) async {
    final time = now ?? DateTime.now();
    final until = int.tryParse(await _storage.read(key: _untilKey) ?? '');
    if (until != null) {
      final left = DateTime.fromMillisecondsSinceEpoch(until).difference(time);
      // A wait longer than the maximum means the clock was changed.
      if (left > Duration.zero && left <= const Duration(minutes: 5)) {
        return PinResult(false, left);
      }
    }
    if (await _storage.read(key: _pinKey) == pin) {
      await _resetAttempts();
      return const PinResult(true);
    }
    final failures = (int.tryParse(await _storage.read(key: _failsKey) ?? '') ?? 0) + 1;
    await _storage.write(key: _failsKey, value: '$failures');
    final wait = waitAfter(failures);
    if (wait > Duration.zero) {
      await _storage.write(key: _untilKey, value: '${time.add(wait).millisecondsSinceEpoch}');
    }
    return PinResult(false, wait);
  }

  static Future<bool> isBiometricAvailable() async {
    try {
      return await _localAuth.canCheckBiometrics &&
          (await _localAuth.getAvailableBiometrics()).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> authenticateWithBiometric({
    String reason = 'Unlock to open this note',
  }) =>
      _authenticate(reason, biometricOnly: true);

  /// Biometrics or the phone's passcode. Used when the PIN is forgotten.
  static Future<bool> authenticateWithDevice({required String reason}) =>
      _authenticate(reason, biometricOnly: false);

  static Future<bool> _authenticate(String reason, {required bool biometricOnly}) async {
    if (authenticating) return false;
    authenticating = true;
    try {
      return await _localAuth.authenticate(
        localizedReason: reason,
        options: AuthenticationOptions(stickyAuth: true, biometricOnly: biometricOnly),
      );
    } catch (_) {
      return false;
    } finally {
      authenticating = false;
    }
  }
}
