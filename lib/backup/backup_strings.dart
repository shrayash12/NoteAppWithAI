import 'package:intl/intl.dart';
import 'backup_data.dart';
import 'backup_models.dart';

/// Words used by the backup screens. English only for now: the rest of the app
/// is translated, this section is not yet.
class BackupStrings {
  BackupStrings._();

  static String status(BackupStatus s) {
    switch (s) {
      case BackupStatus.notBackedUp:
        return 'Not backed up yet';
      case BackupStatus.idle:
        return 'Up to date';
      case BackupStatus.preparing:
        return 'Preparing backup…';
      case BackupStatus.encrypting:
        return 'Encrypting backup…';
      case BackupStatus.uploading:
        return 'Uploading backup…';
      case BackupStatus.completed:
        return 'Backup completed';
      case BackupStatus.waitingForInternet:
        return 'Waiting for internet';
      case BackupStatus.failed:
        return 'Backup failed';
      case BackupStatus.restoring:
        return 'Restore in progress…';
      case BackupStatus.restoreCompleted:
        return 'Restore completed';
      case BackupStatus.restoreFailed:
        return 'Restore failed';
    }
  }

  static String problem(BackupProblem? p, {String? detail}) {
    switch (p) {
      case BackupProblem.notSignedIn:
        return 'Sign in to back up your notes.';
      case BackupProblem.recoveryNotSetUp:
        return 'Set up your recovery key first. Backups are encrypted with it.';
      case BackupProblem.needsRecoveryKey:
        return 'This phone doesn\'t have your backup key yet. Enter your recovery key to unlock backups.';
      case BackupProblem.wrongRecoveryKey:
        switch (detail) {
          case 'wrongLength':
            return 'That recovery key is too short or too long. It has 36 letters and numbers.';
          case 'badCharacter':
            return 'The recovery key has a character that is not allowed. Check it again.';
          case 'badChecksum':
            return 'The last 4 characters don\'t match, so there is a typing mistake somewhere. Check it again.';
          default:
            return 'That is not the right recovery key.';
        }
      case BackupProblem.noInternet:
        return 'No internet connection. SmartNotes will try again when you are back online.';
      case BackupProblem.wifiOnly:
        return 'Waiting for Wi-Fi, because "Back up on Wi-Fi only" is on.';
      case BackupProblem.permissionDenied:
        return 'This account is not allowed to use that backup.';
      case BackupProblem.backupDamaged:
        return 'This backup is damaged or was changed, so it can\'t be restored. Nothing on your phone was changed. Try another backup.';
      case BackupProblem.backupTooNew:
        return 'This backup was made by a newer version of SmartNotes. Update the app to restore it.';
      case BackupProblem.noSpace:
        return 'Not enough free space on this phone to make the backup.';
      case BackupProblem.other:
      case null:
        return 'Something went wrong. Nothing was lost. Please try again.';
    }
  }

  static String missingReason(MissingReason r) {
    switch (r) {
      case MissingReason.notOnPhone:
        return 'The file is not on this phone and was never uploaded from the phone that made it.';
      case MissingReason.gone:
        return 'The file no longer exists in the cloud.';
      case MissingReason.blocked:
        return 'The cloud refused access to the file (Storage rules).';
      case MissingReason.download:
        return 'The download failed. Back Up Now tries again.';
      case MissingReason.badName:
        return 'The file has a name that can\'t be backed up.';
    }
  }

  static String size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
    return '${(bytes / 1073741824).toStringAsFixed(2)} GB';
  }

  static String when(DateTime t) => DateFormat('d MMM yyyy, h:mm a').format(t.toLocal());

  static const lostKeyWarning =
      'If you lose this key and every phone that is signed in to SmartNotes, '
      'your backups cannot be opened by anyone. Not by us, and not by the server. '
      'We cannot recover them for you. Your notes that are already synced stay '
      'available when you sign in.';
}
