import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../models/note.dart';
import '../models/note_version.dart';
import '../providers/notes_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/animated_notification.dart';

/// Lists the saved versions of one note. Pops with the restored [Note] when a
/// version is restored, so the editor that opened it can show the new text.
class VersionHistoryScreen extends StatelessWidget {
  final Note note;
  const VersionHistoryScreen({super.key, required this.note});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final provider = context.read<NotesProvider>();
    return Scaffold(
      backgroundColor: AppTheme.getBackgroundColor(context),
      appBar: AppBar(
        title: Text(l10n.versionHistory),
        backgroundColor: AppTheme.getBackgroundColor(context),
        elevation: 0,
      ),
      body: StreamBuilder<List<NoteVersion>>(
        stream: provider.watchVersions(note.id),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return _Message(icon: Icons.error_outline, text: l10n.aiErrorGeneric);
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final versions = snapshot.data!;
          if (versions.isEmpty) {
            return _Message(icon: Icons.history, text: l10n.versionsEmpty);
          }
          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: versions.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, i) => _VersionTile(
              version: versions[i],
              onTap: () => _preview(context, versions[i]),
            ),
          );
        },
      ),
    );
  }

  Future<void> _preview(BuildContext context, NoteVersion version) async {
    final restore = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _VersionPreview(version: version),
    );
    if (restore != true || !context.mounted) return;
    final provider = context.read<NotesProvider>();
    final l10n = AppLocalizations.of(context);
    final restored = await provider.restoreVersion(note, version);
    if (!context.mounted) return;
    AnimatedNotification.show(
      context,
      type: NotificationType.success,
      customMessage: l10n.versionRestored,
    );
    Navigator.of(context).pop(restored);
  }
}

String versionPreviewText(NoteVersion v) {
  final items = v.checklistItems;
  if (items != null && items.isNotEmpty) {
    return items.map((e) => '${e.isChecked ? '☑' : '☐'} ${e.text}').join('\n');
  }
  return v.content;
}

String _reasonLabel(AppLocalizations l10n, String reason) {
  switch (reason) {
    case VersionReason.beforeEdit:
      return l10n.versionReasonBeforeEdit;
    case VersionReason.exit:
      return l10n.versionReasonExit;
    case VersionReason.manual:
      return l10n.versionReasonManual;
    case VersionReason.beforeRestore:
      return l10n.versionReasonBeforeRestore;
    default:
      return l10n.versionReasonPeriodic;
  }
}

class _VersionTile extends StatelessWidget {
  final NoteVersion version;
  final VoidCallback onTap;
  const _VersionTile({required this.version, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = versionPreviewText(version).trim();
    final when = DateFormat.yMMMd().add_jm().format(version.createdAt);
    final meta = [
      _reasonLabel(l10n, version.reason),
      if (version.deviceName.isNotEmpty) version.deviceName,
    ].join(' · ');
    return Material(
      color: AppTheme.getCardColor(context),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(when,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.getTextPrimaryColor(context))),
              const SizedBox(height: 2),
              Text(meta,
                  style: TextStyle(
                      fontSize: 12,
                      color: AppTheme.getTextSecondaryColor(context))),
              const SizedBox(height: 8),
              Text(
                text.isEmpty ? l10n.emptyNote : text,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 14, color: AppTheme.getTextPrimaryColor(context)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VersionPreview extends StatelessWidget {
  final NoteVersion version;
  const _VersionPreview({required this.version});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = versionPreviewText(version);
    return DraggableScrollableSheet(
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, controller) => Container(
        decoration: BoxDecoration(
          color: AppTheme.getCardColor(context),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          children: [
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.all(20),
                children: [
                  Text(
                    DateFormat.yMMMd().add_jm().format(version.createdAt),
                    style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.getTextSecondaryColor(context)),
                  ),
                  const SizedBox(height: 8),
                  Text(version.title,
                      style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.getTextPrimaryColor(context))),
                  const SizedBox(height: 12),
                  SelectableText(
                    text.isEmpty ? l10n.emptyNote : text,
                    style: TextStyle(
                        fontSize: 16,
                        height: 1.5,
                        color: AppTheme.getTextPrimaryColor(context)),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                l10n.restoreVersionBody,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12,
                    color: AppTheme.getTextSecondaryColor(context)),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: Text(l10n.cancel),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton.icon(
                        onPressed: () => Navigator.pop(context, true),
                        icon: const Icon(Icons.restore),
                        label: Text(l10n.restoreVersion),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Message({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: AppTheme.getTextSecondaryColor(context)),
              const SizedBox(height: 12),
              Text(text,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.getTextSecondaryColor(context))),
            ],
          ),
        ),
      );
}
