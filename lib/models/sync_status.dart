/// Where a note is on its way to the cloud.
enum SyncStatus {
  /// Saved on this phone. There is no account to sync it to (guest), or we
  /// don't yet know whether the phone is online.
  localSaved,

  /// Has changes the cloud hasn't confirmed, and they are not moving right now.
  pending,

  /// Changes are being sent to the cloud.
  syncing,

  /// The cloud confirmed the latest change made on this phone.
  synced,

  /// The cloud refused a change. It is still safe on this phone.
  failed,

  /// Two devices changed the note at the same time; the person must choose.
  conflict,

  /// Changes are waiting for the phone to get online again.
  waitingForNetwork,
}

/// What is known about one note. Everything [deriveSyncStatus] needs.
class SyncFacts {
  /// Signed out (guest): nothing is ever sent anywhere.
  final bool isGuest;

  /// The phone holds changes the cloud hasn't confirmed yet. This comes from
  /// the cloud database itself, so it is only false once the server said so.
  final bool hasUnconfirmedChanges;

  /// True online, false offline, null if not checked yet.
  final bool? isOnline;

  /// How long the unconfirmed changes have been waiting.
  final Duration waiting;

  /// The cloud refused the last change to this note.
  final bool failed;

  /// The server found a conflicting edit on this note.
  final bool hasConflict;

  const SyncFacts({
    this.isGuest = false,
    this.hasUnconfirmedChanges = false,
    this.isOnline,
    this.waiting = Duration.zero,
    this.failed = false,
    this.hasConflict = false,
  });
}

/// If changes have been waiting this long while online, say "waiting" rather
/// than "syncing": they are queued, not moving.
const Duration syncStalledAfter = Duration(seconds: 20);

/// The one place that decides which status a note shows.
///
/// A note is only [SyncStatus.synced] when it has no unconfirmed changes, so a
/// note that was saved on the phone but not uploaded can never show as synced,
/// whatever the network looks like.
SyncStatus deriveSyncStatus(SyncFacts f) {
  if (f.hasConflict) return SyncStatus.conflict;
  if (f.isGuest) return SyncStatus.localSaved;
  if (f.failed) return SyncStatus.failed;
  if (!f.hasUnconfirmedChanges) return SyncStatus.synced;
  switch (f.isOnline) {
    case null:
      return SyncStatus.localSaved;
    case false:
      return SyncStatus.waitingForNetwork;
    case true:
      return f.waiting >= syncStalledAfter
          ? SyncStatus.pending
          : SyncStatus.syncing;
  }
}

/// Counts for the Sync Status screen.
class SyncSummary {
  final int total;
  final int pending; // changes not confirmed yet (any of pending, syncing, waiting, local)
  final int failed;
  final int conflicts;
  final bool? isOnline;
  final bool isSyncing;
  final DateTime? lastSyncedAt;

  const SyncSummary({
    this.total = 0,
    this.pending = 0,
    this.failed = 0,
    this.conflicts = 0,
    this.isOnline,
    this.isSyncing = false,
    this.lastSyncedAt,
  });

  /// The status for the account as a whole. The most urgent thing wins.
  SyncStatus get overall {
    if (conflicts > 0) return SyncStatus.conflict;
    if (failed > 0) return SyncStatus.failed;
    if (pending > 0) {
      if (isOnline == false) return SyncStatus.waitingForNetwork;
      return isSyncing ? SyncStatus.syncing : SyncStatus.pending;
    }
    return SyncStatus.synced;
  }
}
