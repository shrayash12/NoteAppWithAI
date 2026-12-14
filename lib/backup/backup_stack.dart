import '../models/note.dart';
import '../utils/device_identity.dart';
import '../utils/notification_service.dart';
import 'backup_cloud.dart';
import 'backup_data.dart';
import 'backup_keys.dart';
import 'backup_service.dart';
import 'device_integration.dart';
import 'restore_service.dart';

/// Matches `version:` in pubspec.yaml. Shown with each backup so it is clear
/// which app made it. Update it with the app version.
const kAppVersion = '1.1.0+13';

/// The backup parts for one signed-in account, built the same way in the app
/// and in the background task.
class BackupStack {
  BackupStack(this.cloud, this.keys, this.service, this.restore);

  final BackupCloud cloud;
  final BackupKeyManager keys;
  final BackupService service;
  final RestoreService restore;

  static Future<BackupStack> forUser(String uid) async {
    await DeviceIdentity.id();
    final cloud = FirebaseBackupCloud();
    final keys = BackupKeyManager(cloud: cloud);
    final service = BackupService(
      cloud: cloud,
      keys: keys,
      sourceFor: (u) => FirestoreBackupSource(u),
      connectivity: const DeviceConnectivity(),
      appVersion: kAppVersion,
      deviceName: DeviceIdentity.label,
    );
    final restore = RestoreService(
      cloud: cloud,
      keys: keys,
      target: FirestoreRestoreTarget(uid),
      deviceName: DeviceIdentity.label,
      onRemindersChanged: _rescheduleReminders,
    );
    await service.start(uid);
    return BackupStack(cloud, keys, service, restore);
  }

  static Future<void> _rescheduleReminders(List<Note> notes) async {
    final now = DateTime.now();
    for (final n in notes) {
      final t = n.reminderDateTime;
      if (!n.isDeleted && t != null && t.isAfter(now)) {
        await NotificationService.scheduleNoteReminder(
            noteId: n.id, noteTitle: n.title, reminderTime: t);
      }
    }
  }

  void dispose() {
    service.dispose();
    restore.dispose();
  }
}
