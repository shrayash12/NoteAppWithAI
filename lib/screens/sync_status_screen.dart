import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../models/note.dart';
import '../models/sync_status.dart';
import '../providers/notes_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/sync_status_chip.dart';
import 'conflict_screen.dart';

/// Shows whether notes are safely in the cloud, and lets the person act on it.
class SyncStatusScreen extends StatelessWidget {
  const SyncStatusScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final provider = context.watch<NotesProvider>();
    final summary = provider.syncSummary;
    final isGuest = provider.isGuestMode;
    final attention = provider.notesNeedingAttention;
    final primary = AppTheme.getTextPrimaryColor(context);
    final secondary = AppTheme.getTextSecondaryColor(context);

    Widget row(String label, String value, {Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Expanded(child: Text(label, style: TextStyle(color: secondary))),
              Text(value,
                  style: TextStyle(
                      fontWeight: FontWeight.w600, color: color ?? primary)),
            ],
          ),
        );

    return Scaffold(
      backgroundColor: AppTheme.getBackgroundColor(context),
      appBar: AppBar(
        title: Text(l10n.syncStatusTitle),
        backgroundColor: AppTheme.getBackgroundColor(context),
        elevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.getCardColor(context),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(l10n.syncOverall,
                        style: TextStyle(color: secondary)),
                    const Spacer(),
                    SyncStatusLabel(
                      status: isGuest ? SyncStatus.localSaved : summary.overall,
                    ),
                  ],
                ),
                const Divider(height: 24),
                if (isGuest)
                  Text(l10n.syncGuestHint, style: TextStyle(color: secondary))
                else ...[
                  row(l10n.syncPendingNotes, '${summary.pending}'),
                  row(l10n.syncFailedNotes, '${summary.failed}',
                      color: summary.failed > 0 ? Colors.red.shade600 : null),
                  row(l10n.syncConflicts, '${summary.conflicts}',
                      color: summary.conflicts > 0
                          ? Colors.deepOrange.shade600
                          : null),
                  row(
                    l10n.syncLastSynced,
                    summary.lastSyncedAt == null
                        ? l10n.syncNever
                        : DateFormat.yMMMd().add_jm().format(summary.lastSyncedAt!),
                  ),
                  row(
                    l10n.syncActivity,
                    summary.isSyncing ? l10n.syncSyncing : l10n.syncIdle,
                  ),
                ],
              ],
            ),
          ),
          if (!isGuest) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: summary.isSyncing ? null : provider.syncNow,
                    icon: const Icon(Icons.sync),
                    label: Text(l10n.syncNow),
                  ),
                ),
                if (summary.failed > 0) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: provider.retryFailed,
                      icon: const Icon(Icons.refresh),
                      label: Text(l10n.syncRetryFailed),
                    ),
                  ),
                ],
              ],
            ),
            if (summary.pending == 0 &&
                summary.failed == 0 &&
                summary.conflicts == 0) ...[
              const SizedBox(height: 16),
              Center(
                child: Text(l10n.syncAllGood, style: TextStyle(color: secondary)),
              ),
            ],
          ],
          if (attention.isNotEmpty) ...[
            const SizedBox(height: 24),
            Text(l10n.syncAttention,
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600, color: secondary)),
            const SizedBox(height: 8),
            for (final note in attention) _AttentionTile(note: note),
          ],
        ],
      ),
    );
  }
}

class _AttentionTile extends StatelessWidget {
  final Note note;
  const _AttentionTile({required this.note});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final provider = context.read<NotesProvider>();
    final error = provider.syncErrorOf(note.id);
    return Card(
      color: AppTheme.getCardColor(context),
      child: ListTile(
        title: Text(note.title.isEmpty ? l10n.untitledNote : note.title,
            maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: note.hasConflict
            ? Text(l10n.conflictBanner)
            : Text(error == 'not-found'
                ? l10n.syncErrorMissing
                : error == 'permission-denied'
                    ? l10n.syncErrorRefused
                    : l10n.syncErrorOther),
        trailing: SyncStatusChip(noteId: note.id),
        onTap: note.hasConflict
            ? () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => ConflictScreen(noteId: note.id)))
            : null,
      ),
    );
  }
}
