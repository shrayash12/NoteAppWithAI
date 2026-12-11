import 'package:cloud_firestore/cloud_firestore.dart';

/// What the backup system is doing, for the status line.
enum BackupStatus {
  notBackedUp,
  idle,
  preparing,
  encrypting,
  uploading,
  completed,
  waitingForInternet,
  failed,
  restoring,
  restoreCompleted,
  restoreFailed,
}

/// Why a backup or restore did not finish, in words a person can act on.
enum BackupProblem {
  notSignedIn,
  recoveryNotSetUp,
  needsRecoveryKey,
  wrongRecoveryKey,
  noInternet,
  wifiOnly,
  permissionDenied,
  backupDamaged,
  backupTooNew,
  noSpace,
  other,
}

class BackupException implements Exception {
  final BackupProblem problem;
  final String? detail;
  const BackupException(this.problem, [this.detail]);
  @override
  String toString() => 'BackupException(${problem.name})';
}

/// One backup in the history. Holds no note text, only facts about the file.
class BackupInfo {
  static const formatVersion = 1;

  final String id;
  final String userId;
  final DateTime createdAt;
  final int formatVer;
  final String appVersion;
  final int sizeBytes;
  final int noteCount;
  final int trashedCount;
  final int attachmentCount;
  final int missingAttachments;
  final int versionCount;

  /// SHA-256 of the encrypted file.
  final String checksum;

  /// Which master key opens it.
  final String keyId;
  final String deviceName;
  final String storagePath;

  /// 'uploading', 'complete' or 'failed'. Only 'complete' backups can be
  /// restored, and a backup is only marked complete after the file is stored.
  final String status;

  const BackupInfo({
    required this.id,
    required this.userId,
    required this.createdAt,
    this.formatVer = formatVersion,
    this.appVersion = '',
    this.sizeBytes = 0,
    this.noteCount = 0,
    this.trashedCount = 0,
    this.attachmentCount = 0,
    this.missingAttachments = 0,
    this.versionCount = 0,
    this.checksum = '',
    this.keyId = '',
    this.deviceName = '',
    this.storagePath = '',
    this.status = 'uploading',
  });

  bool get isComplete => status == 'complete';

  BackupInfo copyWith({String? status, int? sizeBytes, String? checksum}) => BackupInfo(
        id: id,
        userId: userId,
        createdAt: createdAt,
        formatVer: formatVer,
        appVersion: appVersion,
        sizeBytes: sizeBytes ?? this.sizeBytes,
        noteCount: noteCount,
        trashedCount: trashedCount,
        attachmentCount: attachmentCount,
        missingAttachments: missingAttachments,
        versionCount: versionCount,
        checksum: checksum ?? this.checksum,
        keyId: keyId,
        deviceName: deviceName,
        storagePath: storagePath,
        status: status ?? this.status,
      );

  Map<String, dynamic> toMap() => {
        'userId': userId,
        'createdAt': Timestamp.fromDate(createdAt),
        'formatVersion': formatVer,
        'appVersion': appVersion,
        'sizeBytes': sizeBytes,
        'noteCount': noteCount,
        'trashedCount': trashedCount,
        'attachmentCount': attachmentCount,
        'missingAttachments': missingAttachments,
        'versionCount': versionCount,
        'checksum': checksum,
        'keyId': keyId,
        'deviceName': deviceName,
        'storagePath': storagePath,
        'status': status,
        'encryption': 'AES-256-GCM',
      };

  factory BackupInfo.fromMap(String id, Map<String, dynamic> m) => BackupInfo(
        id: id,
        userId: m['userId'] ?? '',
        createdAt: (m['createdAt'] as Timestamp?)?.toDate() ?? DateTime.fromMillisecondsSinceEpoch(0),
        formatVer: m['formatVersion'] ?? 1,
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
        status: m['status'] ?? 'uploading',
      );
}
