import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';
import '../firebase_options.dart';
import '../utils/local_files.dart';
import 'backup_service.dart';
import 'backup_stack.dart';

const _taskName = 'smartnotes.backup.check';
const _uniqueName = 'smartnotes.backup.periodic';

/// Entry point the operating system starts in the background. Must be a
/// top-level function.
@pragma('vm:entry-point')
void backupCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
        FirebaseFirestore.instance.settings = const Settings(
          persistenceEnabled: true,
          cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
        );
        FirebaseStorage.instance
          ..setMaxUploadRetryTime(const Duration(seconds: 30))
          ..setMaxDownloadRetryTime(const Duration(seconds: 30))
          ..setMaxOperationRetryTime(const Duration(seconds: 30));
      }
      await LocalFiles.init();
      // The signed-in user is restored from the phone; wait for it.
      final user = await FirebaseAuth.instance.authStateChanges().first;
      if (user == null) return true; // signed out: nothing to back up
      final stack = await BackupStack.forUser(user.uid);
      try {
        final outcome = await stack.service.runScheduledCheck();
        // Retry later only when it failed; "skipped" (off, waiting for Wi-Fi,
        // no key) is not a failure.
        return outcome != BackupOutcome.failed;
      } finally {
        stack.dispose();
      }
    } catch (e) {
      debugPrint('Background backup stopped (${e.runtimeType})');
      return false;
    }
  });
}

/// Best-effort background backups.
///
///  - Android: WorkManager runs a periodic job about once a day when the phone
///    has a network. Android may delay it (battery saver, Doze), and never
///    runs it sooner than every 15 minutes.
///  - iOS: BGTaskScheduler. iOS decides when (or whether) to run it, based on
///    how the person uses the phone, battery and network. There is no exact
///    time and it can be skipped for days.
///
/// So the app also backs up when it is opened and shortly after changes while
/// it is running. The background job is only a safety net.
class BackupBackground {
  BackupBackground._();

  static bool _ready = false;

  static bool get _supported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static Future<void> schedule() async {
    if (!_supported) return;
    try {
      if (!_ready) {
        await Workmanager().initialize(backupCallbackDispatcher);
        _ready = true;
      }
      await Workmanager().registerPeriodicTask(
        _uniqueName,
        _taskName,
        frequency: const Duration(hours: 24),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
        constraints: Constraints(networkType: NetworkType.connected),
      );
    } catch (e) {
      // A scheduling problem must never affect the app.
      debugPrint('Background backup not scheduled (${e.runtimeType})');
    }
  }

  static Future<void> cancel() async {
    if (!_supported || !_ready) return;
    try {
      await Workmanager().cancelByUniqueName(_uniqueName);
    } catch (_) {}
  }

  /// A check when the app opens: catches up on anything the background job
  /// missed. Does nothing if automatic backup is off or nothing is due.
  static Future<void> runIfDue(BackupService service) async {
    try {
      await service.runScheduledCheck();
    } catch (_) {}
  }
}
