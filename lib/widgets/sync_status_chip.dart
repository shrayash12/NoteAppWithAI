import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../models/sync_status.dart';
import '../providers/notes_provider.dart';

/// The icon, colour and words for each sync status.
class SyncStatusStyle {
  final IconData icon;
  final Color color;
  final String label;
  const SyncStatusStyle(this.icon, this.color, this.label);

  factory SyncStatusStyle.of(SyncStatus status, AppLocalizations l10n) {
    switch (status) {
      case SyncStatus.localSaved:
        return SyncStatusStyle(
            Icons.smartphone, Colors.blueGrey, l10n.syncSavedOnDevice);
      case SyncStatus.pending:
        return SyncStatusStyle(
            Icons.schedule, Colors.orange.shade700, l10n.syncWaiting);
      case SyncStatus.syncing:
        return SyncStatusStyle(Icons.sync, Colors.blue, l10n.syncSyncing);
      case SyncStatus.synced:
        return SyncStatusStyle(
            Icons.cloud_done_outlined, Colors.green.shade600, l10n.syncSynced);
      case SyncStatus.failed:
        return SyncStatusStyle(
            Icons.error_outline, Colors.red.shade600, l10n.syncFailed);
      case SyncStatus.conflict:
        return SyncStatusStyle(Icons.warning_amber_rounded,
            Colors.deepOrange.shade600, l10n.syncConflict);
      case SyncStatus.waitingForNetwork:
        return SyncStatusStyle(
            Icons.cloud_off, Colors.grey.shade600, l10n.syncWaitingNetwork);
    }
  }
}

/// A small "Synced" / "Waiting to sync" label for a note, kept up to date as
/// the status changes. Tap it to see what is going on.
class SyncStatusChip extends StatelessWidget {
  final String noteId;
  final VoidCallback? onTap;
  const SyncStatusChip({super.key, required this.noteId, this.onTap});

  @override
  Widget build(BuildContext context) {
    final status =
        context.select<NotesProvider, SyncStatus>((p) => p.syncStatusOf(noteId));
    return SyncStatusLabel(status: status, onTap: onTap);
  }
}

/// The label for a given status (also used for the whole account).
class SyncStatusLabel extends StatelessWidget {
  final SyncStatus status;
  final VoidCallback? onTap;
  const SyncStatusLabel({super.key, required this.status, this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final style = SyncStatusStyle.of(status, l10n);
    return Semantics(
      label: style.label,
      button: onTap != null,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (status == SyncStatus.syncing)
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                      strokeWidth: 1.8, color: style.color),
                )
              else
                Icon(style.icon, size: 14, color: style.color),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  style.label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: style.color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A single small icon for note lists. Shows nothing for notes that are fine,
/// so lists stay clean: only notes that need attention or are on their way
/// show anything.
class SyncBadge extends StatelessWidget {
  final String noteId;
  const SyncBadge({super.key, required this.noteId});

  @override
  Widget build(BuildContext context) {
    final status =
        context.select<NotesProvider, SyncStatus>((p) => p.syncStatusOf(noteId));
    if (status == SyncStatus.synced || status == SyncStatus.localSaved) {
      return const SizedBox.shrink();
    }
    final style = SyncStatusStyle.of(status, AppLocalizations.of(context));
    return Tooltip(
      message: style.label,
      child: Icon(style.icon, size: 14, color: style.color),
    );
  }
}
