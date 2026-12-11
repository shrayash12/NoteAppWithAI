import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../models/note.dart';
import '../providers/notes_provider.dart';
import '../theme/app_theme.dart';
import '../utils/retention_policy.dart';
import '../widgets/animated_notification.dart';

/// Recently Deleted: notes stay here for 30 days before they are removed.
class TrashScreen extends StatelessWidget {
  const TrashScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final provider = context.watch<NotesProvider>();
    final trash = provider.trash;
    return Scaffold(
      backgroundColor: AppTheme.getBackgroundColor(context),
      appBar: AppBar(
        title: Text(l10n.trashTitle),
        backgroundColor: AppTheme.getBackgroundColor(context),
        elevation: 0,
        actions: [
          if (trash.isNotEmpty)
            TextButton(
              onPressed: () => _confirmEmpty(context, trash.length),
              child: Text(l10n.emptyTrash,
                  style: const TextStyle(color: Colors.red)),
            ),
        ],
      ),
      body: trash.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.delete_outline,
                        size: 56, color: AppTheme.getTextSecondaryColor(context)),
                    const SizedBox(height: 12),
                    Text(l10n.trashEmptyTitle,
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.getTextPrimaryColor(context))),
                    const SizedBox(height: 6),
                    Text(l10n.trashEmptyBody,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: AppTheme.getTextSecondaryColor(context))),
                  ],
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: trash.length + 1,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, i) => i == 0
                  ? Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(l10n.trashEmptyBody,
                          style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.getTextSecondaryColor(context))),
                    )
                  : _TrashTile(note: trash[i - 1]),
            ),
    );
  }

  Future<void> _confirmEmpty(BuildContext context, int count) async {
    final l10n = AppLocalizations.of(context);
    final provider = context.read<NotesProvider>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.emptyTrashTitle),
        content: Text(l10n.emptyTrashBody(count)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.cancel)),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.emptyTrash,
                style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await provider.emptyTrash();
    if (!context.mounted) return;
    AnimatedNotification.show(context,
        type: NotificationType.deleted, customMessage: l10n.trashEmptied);
  }
}

class _TrashTile extends StatelessWidget {
  final Note note;
  const _TrashTile({required this.note});

  String get _preview {
    final items = note.checklistItems;
    if (items != null && items.isNotEmpty) {
      return items.map((e) => e.text).join(', ');
    }
    return note.content.trim();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final provider = context.read<NotesProvider>();
    final deletedAt = note.deletedAt!;
    final left = trashRetention - DateTime.now().difference(deletedAt);
    final daysLeft = left.inDays + (left.inHours % 24 > 0 ? 1 : 0);
    final preview = _preview;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.getCardColor(context),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(note.title.isEmpty ? l10n.untitledNote : note.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.getTextPrimaryColor(context))),
          if (preview.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(preview,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 14,
                    color: AppTheme.getTextSecondaryColor(context))),
          ],
          const SizedBox(height: 8),
          Text(
            '${l10n.deletedOn(DateFormat.yMMMd().add_jm().format(deletedAt))} · '
            '${daysLeft <= 1 ? l10n.lastDayLeft : l10n.daysLeft(daysLeft)}',
            style: TextStyle(
                fontSize: 12, color: AppTheme.getTextSecondaryColor(context)),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton.icon(
                onPressed: () async {
                  await provider.restoreFromTrash(note.id);
                  if (!context.mounted) return;
                  AnimatedNotification.show(context,
                      type: NotificationType.success,
                      customMessage: l10n.noteRestored);
                },
                icon: const Icon(Icons.restore, size: 18),
                label: Text(l10n.restore),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () => _confirmDelete(context),
                icon: const Icon(Icons.delete_forever, size: 18, color: Colors.red),
                label: Text(l10n.deleteForever,
                    style: const TextStyle(color: Colors.red)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final provider = context.read<NotesProvider>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.deleteForeverTitle),
        content: Text(l10n.deleteForeverBody),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.cancel)),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.deleteForever,
                style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await provider.deletePermanently(note.id);
    if (!context.mounted) return;
    AnimatedNotification.show(context,
        type: NotificationType.deleted, customMessage: l10n.noteDeletedForever);
  }
}
