import 'dart:convert';
import 'dart:typed_data';
import 'backup_cloud.dart';
import 'backup_crypto.dart';
import 'backup_models.dart';
import 'key_store.dart';
import 'recovery_key.dart';

/// What this phone can do with backups of an account.
enum KeyState {
  /// No recovery key was ever set up for this account.
  notSetUp,

  /// This phone holds the key: it can make and open backups.
  ready,

  /// A key exists in the cloud but this phone doesn't have it (a new phone or
  /// a reinstall). The recovery key unlocks it.
  needsRecoveryKey,
}

/// A recovery key that was made but isn't active until the person has typed
/// it back correctly.
class PendingRecoveryKey {
  /// The text to show once. Not stored anywhere.
  final String text;
  final Uint8List _bytes;
  final Uint8List _masterKey;
  final KeyEnvelope envelope;
  PendingRecoveryKey._(this.text, this._bytes, this._masterKey, this.envelope);
}

/// Makes, stores and unlocks the key that protects backups.
///
///  - The master key lives in the phone's secure storage and nowhere else.
///  - The recovery key is never stored: not here, not in the cloud.
///  - The cloud holds only the master key *locked* by the recovery key.
///
/// Signing in does not unlock backups, and the recovery key does not sign
/// anyone in: the two are checked separately.
class BackupKeyManager {
  BackupKeyManager({
    required this.cloud,
    SecureKeyStore? store,
    BackupCrypto? crypto,
  })  : _store = store ?? const PlatformKeyStore(),
        crypto = crypto ?? BackupCrypto();

  final BackupCloud cloud;
  final SecureKeyStore _store;
  final BackupCrypto crypto;

  static String _masterName(String uid) => 'backup_master_key_$uid';
  static String _idName(String uid) => 'backup_master_key_id_$uid';

  Future<Uint8List?> masterKey(String uid) async {
    final raw = await _store.read(_masterName(uid));
    return raw == null ? null : base64Decode(raw);
  }

  Future<String?> keyId(String uid) => _store.read(_idName(uid));

  Future<bool> hasLocalKey(String uid) async => await masterKey(uid) != null;

  /// [KeyState] of this phone. Needs the internet only when the phone has no
  /// key yet.
  Future<KeyState> state(String uid) async {
    if (await hasLocalKey(uid)) return KeyState.ready;
    final KeyEnvelope? envelope;
    try {
      envelope = await cloud.getEnvelope(uid);
    } on BackupCryptoException {
      return KeyState.needsRecoveryKey; // there is something, but unreadable here
    } catch (e) {
      throw const BackupException(BackupProblem.noInternet);
    }
    return envelope == null ? KeyState.notSetUp : KeyState.needsRecoveryKey;
  }

  Future<void> _keep(String uid, Uint8List master, String keyId) async {
    await _store.write(_masterName(uid), base64Encode(master));
    await _store.write(_idName(uid), keyId);
  }

  // ── First set-up ─────────────────────────────────────────────────────────

  /// Makes a new master key and recovery key. Nothing is saved yet: call
  /// [confirmSetup] once the person has written the key down and typed it.
  Future<PendingRecoveryKey> beginSetup(String uid) async {
    final existing = await _existing(uid);
    if (existing != null) {
      // Never replace a key that already protects backups.
      throw const BackupException(BackupProblem.needsRecoveryKey);
    }
    final master = crypto.newMasterKey();
    final recovery = RecoveryKey.generateBytes();
    final id = crypto.newKeyId();
    final envelope = await crypto.wrapMasterKey(
        masterKey: master, recoveryBytes: recovery, keyId: id);
    return PendingRecoveryKey._(RecoveryKey.format(recovery), recovery, master, envelope);
  }

  Future<KeyEnvelope?> _existing(String uid) async {
    try {
      return await cloud.getEnvelope(uid);
    } on BackupCryptoException {
      rethrow;
    } catch (_) {
      throw const BackupException(BackupProblem.noInternet);
    }
  }

  /// Checks what was typed against [pending] and, if it matches, saves the
  /// locked key to the cloud and the master key to this phone.
  Future<void> confirmSetup(String uid, PendingRecoveryKey pending, String typed) async {
    _checkTyped(pending, typed);
    await _verify(pending);
    try {
      await cloud.putEnvelope(uid, pending.envelope);
    } catch (_) {
      throw const BackupException(BackupProblem.noInternet);
    }
    await _keep(uid, pending._masterKey, pending.envelope.keyId);
  }

  // ── New phone ────────────────────────────────────────────────────────────

  /// Unlocks the account's master key with the recovery key and keeps it on
  /// this phone.
  Future<void> unlock(String uid, String typed) async {
    final parsed = RecoveryKey.parse(typed);
    if (!parsed.isValid) {
      throw BackupException(BackupProblem.wrongRecoveryKey, parsed.error!.name);
    }
    final envelope = await _existing(uid);
    if (envelope == null) throw const BackupException(BackupProblem.recoveryNotSetUp);
    try {
      final master = await crypto.unwrapMasterKey(
          envelope: envelope, recoveryBytes: parsed.bytes!);
      await _keep(uid, master, envelope.keyId);
    } on WrongRecoveryKeyException {
      throw const BackupException(BackupProblem.wrongRecoveryKey, 'mismatch');
    }
  }

  // ── Replacing the recovery key ───────────────────────────────────────────

  /// Makes a new recovery key for the same master key, so existing backups
  /// stay readable. Needs a phone that already holds the master key. The old
  /// recovery key keeps working until [confirmReplace] succeeds.
  Future<PendingRecoveryKey> beginReplace(String uid) async {
    final master = await masterKey(uid);
    final id = await keyId(uid);
    if (master == null || id == null) {
      throw const BackupException(BackupProblem.needsRecoveryKey);
    }
    final recovery = RecoveryKey.generateBytes();
    final envelope = await crypto.wrapMasterKey(
        masterKey: master, recoveryBytes: recovery, keyId: id);
    return PendingRecoveryKey._(RecoveryKey.format(recovery), recovery, master, envelope);
  }

  /// Checks the typed key and that it really opens the new locked key, then
  /// replaces the old one. If anything fails the old recovery key still works.
  Future<void> confirmReplace(String uid, PendingRecoveryKey pending, String typed) async {
    _checkTyped(pending, typed);
    await _verify(pending);
    try {
      await cloud.putEnvelope(uid, pending.envelope);
    } catch (_) {
      throw const BackupException(BackupProblem.noInternet);
    }
  }

  void _checkTyped(PendingRecoveryKey pending, String typed) {
    final parsed = RecoveryKey.parse(typed);
    if (!parsed.isValid) {
      throw BackupException(BackupProblem.wrongRecoveryKey, parsed.error!.name);
    }
    if (!_same(parsed.bytes!, pending._bytes)) {
      throw const BackupException(BackupProblem.wrongRecoveryKey, 'mismatch');
    }
  }

  /// Proves the new locked key opens with the typed key before it is saved.
  Future<void> _verify(PendingRecoveryKey pending) async {
    final opened = await crypto.unwrapMasterKey(
        envelope: pending.envelope, recoveryBytes: pending._bytes);
    if (!_same(opened, pending._masterKey)) {
      throw const BackupException(BackupProblem.other, 'verify');
    }
  }

  /// Removes the master key from this phone (not from the cloud). Backups
  /// need the recovery key to be opened here again.
  Future<void> forgetOnThisPhone(String uid) async {
    await _store.delete(_masterName(uid));
    await _store.delete(_idName(uid));
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
