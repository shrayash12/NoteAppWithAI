import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'backup_cloud.dart';
import 'backup_crypto.dart';
import 'backup_data.dart';
import 'backup_keys.dart';
import 'backup_models.dart';
import 'backup_policy.dart';
import 'backup_policy.dart' as policy_ show nextBackupAt;

/// Whether the phone can upload right now.
abstract class BackupConnectivity {
  Future<bool> isOnline();
  Future<bool> isOnWifi();
}

enum BackupOutcome {
  /// A new backup was stored and confirmed.
  done,

  /// Nothing changed since the last backup, so none was made.
  upToDate,

  /// Not started: [BackupService.problem] says why.
  skipped,

  /// Started but did not finish: [BackupService.problem] says why.
  failed,
}

/// Makes encrypted backups and keeps the list of them.
///
/// Backups are separate from sync: a note being synced does not make it
/// backed up. A backup only counts as done once the file is in cloud storage
/// at the right size and the server has stored the "complete" record.
class BackupService extends ChangeNotifier {
  BackupService({
    required this.cloud,
    required this.keys,
    required this.sourceFor,
    required this.connectivity,
    BackupCrypto? crypto,
    AttachmentReader? attachments,
    this.policy = BackupPolicy.standard,
    this.appVersion = '',
    this.deviceName = '',
    DateTime Function()? clock,
    Future<Directory> Function()? makeTempDir,
    this.uploadTimeout = const Duration(minutes: 20),
  })  : crypto = crypto ?? keys.crypto,
        attachments = attachments ?? const DeviceAttachmentReader(),
        _clock = clock ?? DateTime.now,
        _makeTempDir = makeTempDir ?? (() => Directory.systemTemp.createTemp('snotes_backup_'));

  final BackupCloud cloud;
  final BackupKeyManager keys;
  final BackupSource Function(String uid) sourceFor;
  final BackupConnectivity connectivity;
  final BackupCrypto crypto;
  final AttachmentReader attachments;
  final BackupPolicy policy;
  final String appVersion;
  final String deviceName;
  final Duration uploadTimeout;
  final DateTime Function() _clock;
  final Future<Directory> Function() _makeTempDir;

  String? _uid;
  BackupStatus _status = BackupStatus.notBackedUp;
  BackupProblem? _problem;
  double _progress = 0;
  bool _running = false;
  bool _auto = true;
  bool _wifiOnly = false;
  List<BackupInfo> _history = [];
  DateTime? _lastSuccess;
  DateTime? _lastChangeAt;
  bool _changed = false;
  Timer? _debounce;
  SharedPreferences? _prefs;

  String? get userId => _uid;
  BackupStatus get status => _status;
  BackupProblem? get problem => _problem;

  /// 0 to 1 while uploading.
  double get progress => _progress;
  bool get isRunning => _running;
  bool get autoEnabled => _auto;
  bool get wifiOnly => _wifiOnly;
  DateTime? get lastSuccess => _lastSuccess;
  bool get changedSinceBackup => _changed;
  List<BackupInfo> get history => List.unmodifiable(_history);

  List<MissingAttachment> _missing = [];

  /// What the last backup made on this phone had to leave out.
  List<MissingAttachment> get missing => List.unmodifiable(_missing);

  /// The newest backup that finished.
  BackupInfo? get latest => _history.where((b) => b.isComplete).firstOrNull;

  DateTime? get nextScheduled => !_auto || _uid == null
      ? null
      : policy_.nextBackupAt(now: _clock(), lastBackupAt: _lastSuccess, changedSinceBackup: _changed, policy: policy);

  String _k(String name) => 'backup_${name}_$_uid';

  Future<SharedPreferences> get _p async => _prefs ??= await SharedPreferences.getInstance();

  // ── Set-up ───────────────────────────────────────────────────────────────

  /// Call when an account is signed in.
  Future<void> start(String uid) async {
    _uid = uid;
    final p = await _p;
    _auto = p.getBool(_k('auto')) ?? true;
    _wifiOnly = p.getBool('backup_wifi_only') ?? false;
    final last = p.getInt(_k('last_success'));
    _lastSuccess = last == null ? null : DateTime.fromMillisecondsSinceEpoch(last);
    _changed = p.getBool(_k('changed')) ?? false;
    final cached = p.getString(_k('history'));
    if (cached != null) {
      try {
        _history = [
          for (final m in jsonDecode(cached) as List)
            _fromCache(Map<String, dynamic>.from(m as Map)),
        ];
      } catch (_) {
        _history = [];
      }
    }
    try {
      _missing = [
        for (final m in jsonDecode(p.getString(_k('missing')) ?? '[]') as List)
          MissingAttachment.fromJson(Map<String, dynamic>.from(m as Map)),
      ];
    } catch (_) {
      _missing = [];
    }
    _status = _lastSuccess == null ? BackupStatus.notBackedUp : BackupStatus.idle;
    _problem = null;
    notifyListeners();
    await cleanStaleTemp();
  }

  /// Call on sign-out.
  void stop() {
    _debounce?.cancel();
    _uid = null;
    _history = [];
    _missing = [];
    _lastSuccess = null;
    _status = BackupStatus.notBackedUp;
    notifyListeners();
  }

  Future<void> setAuto(bool value) async {
    _auto = value;
    (await _p).setBool(_k('auto'), value);
    notifyListeners();
  }

  Future<void> setWifiOnly(bool value) async {
    _wifiOnly = value;
    (await _p).setBool('backup_wifi_only', value);
    notifyListeners();
  }

  // ── History ──────────────────────────────────────────────────────────────

  /// Reloads the backup list from the server. Keeps the old list if offline.
  Future<void> refreshHistory() async {
    final uid = _uid;
    if (uid == null) return;
    try {
      _history = await cloud.listBackups(uid);
      final done = _history.where((b) => b.isComplete);
      if (done.isNotEmpty) {
        final newest = done.first.createdAt;
        if (_lastSuccess == null || newest.isAfter(_lastSuccess!)) {
          _lastSuccess = newest;
        }
      }
      await _saveHistory();
    } catch (e) {
      debugPrint('Backup: history not refreshed (${e.runtimeType})');
    }
    notifyListeners();
  }

  Future<void> _saveHistory() async {
    final p = await _p;
    await p.setString(
        _k('history'),
        jsonEncode([
          for (final b in _history.take(30))
            {
              ...b.toMap(),
              'id': b.id,
              'createdAt': b.createdAt.millisecondsSinceEpoch,
            }
        ]));
  }

  BackupInfo _fromCache(Map<String, dynamic> m) => BackupInfo(
        id: m['id'],
        userId: m['userId'] ?? '',
        createdAt: DateTime.fromMillisecondsSinceEpoch(m['createdAt']),
        appVersion: m['appVersion'] ?? '',
        sizeBytes: m['sizeBytes'] ?? 0,
        noteCount: m['noteCount'] ?? 0,
        trashedCount: m['trashedCount'] ?? 0,
        attachmentCount: m['attachmentCount'] ?? 0,
        missingAttachments: m['missingAttachments'] ?? 0,
        versionCount: m['versionCount'] ?? 0,
        checksum: m['checksum'] ?? '',
        keyId: m['keyId'] ?? '',
        deviceName: m['deviceName'] ?? '',
        storagePath: m['storagePath'] ?? '',
        status: m['status'] ?? 'complete',
      );

  Future<void> deleteBackup(BackupInfo info) async {
    final uid = _uid;
    if (uid == null) return;
    await cloud.deleteBackup(uid, info);
    _history = [for (final b in _history) if (b.id != info.id) b];
    await _saveHistory();
    notifyListeners();
  }

  // ── Knowing when to back up ──────────────────────────────────────────────

  /// Call whenever notes change. Cheap: it only restarts a timer. A backup
  /// starts after [BackupPolicy.quietPeriod] without further changes, so
  /// typing never causes one.
  void onDataChanged() {
    if (_uid == null) return;
    _lastChangeAt = _clock();
    _debounce?.cancel();
    _debounce = Timer(policy.quietPeriod, () => unawaited(_afterQuiet()));
  }

  Future<void> _afterQuiet() async {
    if (!_auto || _running || _uid == null) return;
    // Cheap check first: has anything changed at all?
    final BackupData data;
    try {
      data = await sourceFor(_uid!).read();
    } catch (_) {
      return;
    }
    final p = await _p;
    final changed = data.fingerprint != p.getString(_k('last_fp'));
    if (changed != _changed) {
      _changed = changed;
      await p.setBool(_k('changed'), changed);
      notifyListeners();
    }
    final due = shouldBackUpNow(
      now: _clock(),
      lastBackupAt: _lastSuccess,
      lastChangeAt: _lastChangeAt,
      changedSinceBackup: changed,
      policy: policy,
    );
    if (due) {
      await backUp(manual: false);
    } else if (changed && _lastSuccess != null) {
      // Too soon after the last backup: look again when it is allowed.
      final wait = _lastSuccess!.add(policy.minInterval).difference(_clock());
      _debounce?.cancel();
      _debounce = Timer(wait.isNegative ? policy.quietPeriod : wait,
          () => unawaited(_afterQuiet()));
    }
  }

  /// The scheduled check, for the background task and for app start. Does
  /// nothing if automatic backup is off or nothing is due.
  Future<BackupOutcome> runScheduledCheck() async {
    if (!_auto || _uid == null) return BackupOutcome.skipped;
    final last = _lastSuccess;
    // Too soon after the last one. (An unchanged account is also skipped
    // inside [backUp], which compares what a backup would contain.)
    if (last != null && _clock().difference(last) < policy.minInterval) {
      return BackupOutcome.upToDate;
    }
    return backUp(manual: false);
  }

  // ── Backing up ───────────────────────────────────────────────────────────

  /// Makes a backup. [manual] is true for "Back Up Now". [overrideWifiOnly]
  /// lets the person back up over mobile data once, despite the setting.
  Future<BackupOutcome> backUp({bool manual = true, bool overrideWifiOnly = false}) async {
    final uid = _uid;
    if (uid == null) return _skip(BackupProblem.notSignedIn);
    if (_running) return BackupOutcome.skipped;
    _running = true;
    _problem = null;
    Directory? temp;
    try {
      // 1. Can we?
      _setStatus(BackupStatus.preparing, 0);
      final state = await keys.state(uid);
      if (state == KeyState.notSetUp) return _skip(BackupProblem.recoveryNotSetUp);
      if (state == KeyState.needsRecoveryKey) return _skip(BackupProblem.needsRecoveryKey);
      if (!await connectivity.isOnline()) {
        _problem = BackupProblem.noInternet;
        _setStatus(BackupStatus.waitingForInternet, 0);
        return BackupOutcome.skipped;
      }
      if (_wifiOnly && !overrideWifiOnly && !await connectivity.isOnWifi()) {
        _problem = BackupProblem.wifiOnly;
        _setStatus(BackupStatus.waitingForInternet, 0);
        return BackupOutcome.skipped;
      }
      final master = (await keys.masterKey(uid))!;
      final keyId = (await keys.keyId(uid))!;

      // 2. One consistent copy of the data. Notes are immutable, so edits made
      //    while the backup runs never end up half in it.
      final data = await sourceFor(uid).read();
      final p = await _p;
      final fingerprint = data.fingerprint;
      // "Back Up Now" tries again for files that might be readable this time.
      // Also when something is missing but the reasons aren't known here.
      final unexplained = _missing.isEmpty && (latest?.missingAttachments ?? 0) > 0;
      final retry = manual && (unexplained || _missing.any((m) => isRetryable(m.reason)));
      if (!retry && fingerprint == p.getString(_k('last_fp')) && _lastSuccess != null) {
        _changed = false;
        await p.setBool(_k('changed'), false);
        _setStatus(BackupStatus.completed, 1);
        return BackupOutcome.upToDate;
      }

      // 3. The same id for every retry of the same data: no duplicate records.
      final attempt = _attempt(p, fingerprint);
      final id = attempt ?? const Uuid().v4();
      if (attempt == null) {
        await p.setString(_k('attempt'), jsonEncode({'id': id, 'fp': fingerprint}));
      }
      final now = _clock();

      // 4. Build, then encrypt. The plain file only exists in a private temp
      //    folder and is removed in the finally block below.
      temp = await _makeTempDir();
      final plain = File('${temp.path}/backup.plain');
      final encrypted = File('${temp.path}/backup.snbk');
      final built = await buildBackupContainer(
        data: data,
        attachments: attachments,
        output: plain,
        backupId: id,
        userId: uid,
        keyId: keyId,
        appVersion: appVersion,
        deviceName: deviceName,
        now: now,
      );
      _setStatus(BackupStatus.encrypting, 0);
      final checksum = await crypto.encryptFile(
        source: plain,
        destination: encrypted,
        masterKey: master,
        keyId: keyId,
        backupId: id,
      );
      await plain.delete();
      final size = await encrypted.length();

      // 5. Upload, check what arrived, and only then record it as complete.
      final info = BackupInfo(
        id: id,
        userId: uid,
        createdAt: now,
        appVersion: appVersion,
        sizeBytes: size,
        noteCount: built.noteCount,
        trashedCount: built.trashedCount,
        attachmentCount: built.attachmentCount,
        missingAttachments: built.missingAttachments,
        versionCount: built.versionCount,
        checksum: checksum,
        keyId: keyId,
        deviceName: deviceName,
        storagePath: FirebaseBackupCloud.pathFor(uid, id),
      );
      _setStatus(BackupStatus.uploading, 0);
      await cloud.beginBackup(uid, info);
      await cloud
          .uploadFile(uid, info, encrypted, onProgress: (v) {
            _progress = v;
            notifyListeners();
          })
          .timeout(uploadTimeout);
      final stored = await cloud.storedSize(uid, info);
      if (stored != size) {
        throw const BackupException(BackupProblem.other, 'size mismatch');
      }
      await cloud.completeBackup(uid, info);

      // 6. Done. Remember it, then tidy up old backups.
      final done = info.copyWith(status: 'complete');
      _history = [done, ..._history.where((b) => b.id != id)];
      _lastSuccess = now;
      _changed = false;
      await p.setInt(_k('last_success'), now.millisecondsSinceEpoch);
      await p.setString(_k('last_fp'), fingerprint);
      await p.setBool(_k('changed'), false);
      await p.remove(_k('attempt'));
      _missing = built.missing;
      await p.setString(_k('missing'), jsonEncode([for (final m in _missing) m.toJson()]));
      await _saveHistory();
      _setStatus(BackupStatus.completed, 1);
      unawaited(_prune(uid));
      return BackupOutcome.done;
    } on BackupException catch (e) {
      _problem = e.problem;
      _setStatus(BackupStatus.failed, 0);
      return BackupOutcome.failed;
    } catch (e) {
      // Log the type only: errors can carry file names or other private text.
      debugPrint('Backup failed (${e.runtimeType})');
      _problem = _problemFor(e);
      _setStatus(
          _problem == BackupProblem.noInternet
              ? BackupStatus.waitingForInternet
              : BackupStatus.failed,
          0);
      return BackupOutcome.failed;
    } finally {
      _running = false;
      if (temp != null) {
        try {
          await temp.delete(recursive: true);
        } catch (_) {}
      }
      notifyListeners();
    }
  }

  String? _attempt(SharedPreferences p, String fingerprint) {
    final raw = p.getString(_k('attempt'));
    if (raw == null) return null;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return m['fp'] == fingerprint ? m['id'] as String : null;
    } catch (_) {
      return null;
    }
  }

  BackupOutcome _skip(BackupProblem problem) {
    _problem = problem;
    _setStatus(_lastSuccess == null ? BackupStatus.notBackedUp : BackupStatus.idle, 0);
    return BackupOutcome.skipped;
  }

  void _setStatus(BackupStatus s, double progress) {
    _status = s;
    _progress = progress;
    notifyListeners();
  }

  static BackupProblem _problemFor(Object e) {
    if (e is TimeoutException || e is SocketException) return BackupProblem.noInternet;
    if (e is FileSystemException) {
      final code = e.osError?.errorCode;
      if (code == 28) return BackupProblem.noSpace; // ENOSPC
      return BackupProblem.other;
    }
    final text = e.runtimeType.toString();
    if (text.contains('FirebaseException')) {
      final dynamic fe = e;
      final String code = fe.code as String;
      if (code == 'permission-denied' || code == 'unauthorized' || code == 'unauthenticated') {
        return BackupProblem.permissionDenied;
      }
      if (code == 'unavailable' ||
          code == 'network-request-failed' ||
          code == 'retry-limit-exceeded' ||
          code == 'canceled') {
        return BackupProblem.noInternet;
      }
    }
    return BackupProblem.other;
  }

  /// Removes backups beyond the retention policy, and uploads that never
  /// finished. A failure here never affects the backup that was just made.
  Future<void> _prune(String uid) async {
    try {
      final all = await cloud.listBackups(uid);
      for (final old in backupsToPrune(all, _clock(), policy)) {
        await cloud.deleteBackup(uid, old);
      }
      _history = await cloud.listBackups(uid);
      await _saveHistory();
      notifyListeners();
    } catch (e) {
      debugPrint('Backup: tidy-up skipped (${e.runtimeType})');
    }
  }

  /// Removes plain-text working folders left by a backup that was cut short.
  Future<void> cleanStaleTemp() async {
    try {
      final root = Directory.systemTemp;
      await for (final e in root.list(followLinks: false)) {
        if (e is Directory && e.path.split('/').last.startsWith('snotes_backup_')) {
          final age = _clock().difference((await e.stat()).modified);
          if (age > const Duration(hours: 1)) await e.delete(recursive: true);
        }
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }
}
