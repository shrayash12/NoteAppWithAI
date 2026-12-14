import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../backup/backup_controller.dart';
import '../backup/backup_data.dart';
import '../backup/backup_keys.dart';
import '../backup/backup_models.dart';
import '../backup/backup_service.dart';
import '../backup/backup_strings.dart';
import '../backup/restore_service.dart';
import '../providers/notes_provider.dart';
import '../theme/app_theme.dart';
import 'recovery_key_screen.dart';
import 'restore_screen.dart';

/// Settings → Security & Backup.
class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key});

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  bool _interrupted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final c = context.read<BackupController>();
      if (c.userId != null) {
        final interrupted = await RestoreService.wasInterrupted(c.userId!);
        if (mounted) setState(() => _interrupted = interrupted);
        c.refreshKeyState();
        c.service?.refreshHistory();
      }
    });
  }

  Future<void> _backUpNow(BackupController c) async {
    final service = c.service!;
    if (c.keyState != KeyState.ready) {
      await _fixKey(c);
      return;
    }
    final outcome = await service.backUp(manual: true);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (outcome == BackupOutcome.upToDate) {
      messenger.showSnackBar(const SnackBar(content: Text('Already backed up. Nothing has changed since.')));
    } else if (service.problem == BackupProblem.wifiOnly) {
      messenger.showSnackBar(SnackBar(
        content: Text(BackupStrings.problem(BackupProblem.wifiOnly)),
        action: SnackBarAction(
            label: 'Use mobile data', onPressed: () => service.backUp(manual: true, overrideWifiOnly: true)),
      ));
    }
  }

  /// Which notes lost an attachment in the last backup, grouped by reason.
  void _showMissing(List<MissingAttachment> missing) {
    final notes = context.read<NotesProvider>();
    final titles = {
      for (final n in [...notes.notes, ...notes.trash]) n.id: n.title,
    };
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.getCardColor(context),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        builder: (sheet, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.all(16),
          children: [
            for (final reason in MissingReason.values)
              if (missing.any((m) => m.reason == reason)) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '${missing.where((m) => m.reason == reason).length} · ${BackupStrings.missingReason(reason)}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                for (final m in missing.where((m) => m.reason == reason))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text((titles[m.noteId] ?? '').isEmpty ? 'Untitled note' : titles[m.noteId]!),
                    subtitle: Text(m.kind),
                  ),
              ],
          ],
        ),
      ),
    );
  }

  Future<void> _fixKey(BackupController c) async {
    if (c.keyState == KeyState.needsRecoveryKey) {
      await showRecoveryUnlockDialog(context);
    } else if (c.keyState == KeyState.notSetUp) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => const RecoveryKeyScreen()));
    } else {
      await c.refreshKeyState();
    }
    await c.refreshKeyState();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<BackupController>();
    final isGuest = context.watch<NotesProvider>().isGuestMode;
    final primary = AppTheme.getTextPrimaryColor(context);
    final secondary = AppTheme.getTextSecondaryColor(context);
    final service = c.service;

    Widget card(List<Widget> children) => Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppTheme.getCardColor(context), borderRadius: BorderRadius.circular(16)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        );

    final List<Widget> content;
    if (isGuest || service == null) {
      content = [
        card([
          Text('Sign in to back up your notes',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: primary)),
          const SizedBox(height: 8),
          Text('Backups are stored in your account. In guest mode your notes stay only on this phone.',
              style: TextStyle(color: secondary)),
        ])
      ];
    } else {
      final latest = service.latest;
      final running = service.isRunning;
      final problem = service.problem;
      content = [
        if (_interrupted)
          _notice(
            'A restore was interrupted. Run it again to finish. Nothing will be duplicated.',
            action: 'Restore',
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RestoreScreen())),
          ),
        card([
          Row(children: [
            _statusIcon(service.status),
            const SizedBox(width: 10),
            Expanded(
                child: Text(BackupStrings.status(service.status),
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: primary))),
          ]),
          if (running && service.status == BackupStatus.uploading) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(value: service.progress == 0 ? null : service.progress),
          ] else if (running) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
          if (problem != null && !running) ...[
            const SizedBox(height: 8),
            Text(BackupStrings.problem(problem), style: const TextStyle(color: Colors.orange, height: 1.4)),
          ],
          const SizedBox(height: 12),
          _row('Last backup', service.lastSuccess == null ? 'Never' : BackupStrings.when(service.lastSuccess!)),
          if (service.autoEnabled && service.nextScheduled != null && c.keyState == KeyState.ready)
            _row('Next backup', service.changedSinceBackup ? 'Soon (changes found)' : BackupStrings.when(service.nextScheduled!)),
          if (latest != null) ...[
            _row('Size', BackupStrings.size(latest.sizeBytes)),
            _row('Notes', '${latest.noteCount}${latest.trashedCount > 0 ? ' (+${latest.trashedCount} deleted)' : ''}'),
            _row('Attachments', '${latest.attachmentCount}'),
            if (latest.missingAttachments > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('${latest.missingAttachments} attachments could not be read and are not in this backup.',
                    style: const TextStyle(color: Colors.orange, fontSize: 12)),
              ),
            if (service.missing.isNotEmpty)
              TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () => _showMissing(service.missing),
                child: const Text('See which notes and why'),
              ),
          ],
          const SizedBox(height: 14),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: running ? null : () => _backUpNow(c),
                icon: const Icon(Icons.cloud_upload_outlined),
                label: const Text('Back Up Now'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: running
                    ? null
                    : () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RestoreScreen())),
                icon: const Icon(Icons.restore),
                label: const Text('Restore Backup'),
              ),
            ),
          ]),
        ]),
        card([
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Automatic backup'),
            subtitle: const Text('Backs up a few minutes after you change notes, and once a day.'),
            value: service.autoEnabled,
            onChanged: c.keyState == KeyState.ready ? (v) => service.setAuto(v) : null,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Back up on Wi-Fi only'),
            value: service.wifiOnly,
            onChanged: (v) => service.setWifiOnly(v),
          ),
        ]),
        _recoveryCard(c, card, primary, secondary),
        card([
          Text('Backup history', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: primary)),
          const SizedBox(height: 4),
          Text('The newest ${service.policy.keepAtLeast} backups are always kept, and any backup newer than '
              '${service.policy.keepYoungerThan.inDays} days. Older ones are removed automatically.',
              style: TextStyle(color: secondary, fontSize: 12, height: 1.4)),
          const SizedBox(height: 8),
          if (service.history.isEmpty) Text('No backups yet.', style: TextStyle(color: secondary)),
          for (final b in service.history) _historyTile(b, service),
        ]),
        Text(
            'Backups are encrypted on this phone before upload, so the server only stores data it cannot read. '
            'Backups are separate from sync: syncing keeps your devices up to date, a backup keeps a restorable copy.',
            style: TextStyle(color: secondary, fontSize: 12, height: 1.4)),
      ];
    }

    return Scaffold(
      backgroundColor: AppTheme.getBackgroundColor(context),
      appBar: AppBar(
        title: const Text('Security & Backup'),
        backgroundColor: AppTheme.getBackgroundColor(context),
        elevation: 0,
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: content),
    );
  }

  Widget _recoveryCard(BackupController c, Widget Function(List<Widget>) card, Color primary, Color secondary) {
    final state = c.keyState;
    final String title;
    final String detail;
    final Widget action;
    if (c.keyChecking && state == null) {
      title = 'Checking…';
      detail = '';
      action = const SizedBox.shrink();
    } else if (state == null) {
      title = 'Recovery key status unknown';
      detail = BackupStrings.problem(c.keyProblem ?? BackupProblem.noInternet);
      action = TextButton(onPressed: c.refreshKeyState, child: const Text('Try again'));
    } else {
      switch (state) {
        case KeyState.notSetUp:
          title = 'Not set up';
          detail = 'Set up a recovery key to start encrypted backups.';
          action = FilledButton(
              onPressed: () => _fixKey(c), child: const Text('Set up recovery key'));
        case KeyState.needsRecoveryKey:
          title = 'Needed on this phone';
          detail = 'Your account has a recovery key. Enter it to make or restore backups on this phone.';
          action = FilledButton(onPressed: () => _fixKey(c), child: const Text('Enter recovery key'));
        case KeyState.ready:
          title = 'Set up';
          detail = 'This phone can make and open your backups. Keep your recovery key safe: '
              'you need it on a new phone.';
          action = OutlinedButton(
            onPressed: () async {
              await Navigator.push(
                  context, MaterialPageRoute(builder: (_) => const RecoveryKeyScreen(replacing: true)));
              c.refreshKeyState();
            },
            child: const Text('Replace recovery key'),
          );
      }
    }
    return card([
      Text('Recovery key', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: primary)),
      const SizedBox(height: 4),
      Text(title, style: TextStyle(color: primary)),
      if (detail.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(detail, style: TextStyle(color: secondary, height: 1.4)),
      ],
      const SizedBox(height: 12),
      action,
    ]);
  }

  Widget _historyTile(BackupInfo b, BackupService service) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(b.isComplete ? Icons.check_circle_outline : Icons.error_outline,
            color: b.isComplete ? Colors.green : Colors.orange),
        title: Text(BackupStrings.when(b.createdAt)),
        subtitle: Text(b.isComplete
            ? '${b.noteCount} notes · ${b.attachmentCount} attachments · ${BackupStrings.size(b.sizeBytes)}'
            : 'Unfinished upload'),
        trailing: PopupMenuButton<String>(
          onSelected: (v) async {
            if (v == 'restore') {
              Navigator.push(context, MaterialPageRoute(builder: (_) => RestoreScreen(initial: b)));
            } else if (v == 'delete') {
              final ok = await showDialog<bool>(
                context: context,
                builder: (d) => AlertDialog(
                  title: const Text('Delete this backup?'),
                  content: const Text('This removes this backup point from the cloud. It can\'t be undone.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                    TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
                  ],
                ),
              );
              if (ok == true) await service.deleteBackup(b);
            }
          },
          itemBuilder: (_) => [
            if (b.isComplete) const PopupMenuItem(value: 'restore', child: Text('Restore this backup')),
            const PopupMenuItem(value: 'delete', child: Text('Delete')),
          ],
        ),
      );

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(label, style: TextStyle(color: AppTheme.getTextSecondaryColor(context)))),
          Text(value, style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.getTextPrimaryColor(context))),
        ]),
      );

  Widget _notice(String text, {required String action, required VoidCallback onTap}) => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          Expanded(child: Text(text)),
          TextButton(onPressed: onTap, child: Text(action)),
        ]),
      );

  Widget _statusIcon(BackupStatus s) {
    switch (s) {
      case BackupStatus.completed:
      case BackupStatus.idle:
      case BackupStatus.restoreCompleted:
        return const Icon(Icons.check_circle, color: Colors.green);
      case BackupStatus.failed:
      case BackupStatus.restoreFailed:
        return const Icon(Icons.error, color: Colors.redAccent);
      case BackupStatus.waitingForInternet:
        return const Icon(Icons.cloud_off, color: Colors.orange);
      case BackupStatus.notBackedUp:
        return const Icon(Icons.cloud_queue);
      default:
        return const SizedBox(height: 22, width: 22, child: CircularProgressIndicator(strokeWidth: 2.5));
    }
  }
}
