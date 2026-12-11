import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../backup/backup_controller.dart';
import '../backup/backup_keys.dart';
import '../backup/backup_models.dart';
import '../backup/backup_service.dart';
import '../backup/backup_strings.dart';
import '../backup/restore_planner.dart';
import '../backup/restore_service.dart';
import '../providers/notes_provider.dart';
import '../theme/app_theme.dart';
import 'recovery_key_screen.dart';

enum _Phase { pick, loading, review, applying, done }

/// Choose a backup, check it, see what restoring would do, then confirm.
class RestoreScreen extends StatefulWidget {
  const RestoreScreen({super.key, this.initial});

  /// A backup to start with (from the history list).
  final BackupInfo? initial;

  @override
  State<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends State<RestoreScreen> {
  _Phase _phase = _Phase.pick;
  BackupInfo? _info;
  StagedRestore? _staged;
  RestorePlan? _plan;
  RestoreMode _mode = RestoreMode.merge;
  RestoreResult? _result;
  String? _error;
  bool _loadingList = false;

  BackupController get _backup => context.read<BackupController>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      setState(() => _loadingList = true);
      await _backup.service?.refreshHistory();
      if (!mounted) return;
      setState(() => _loadingList = false);
      if (widget.initial != null) _choose(widget.initial!);
    });
  }

  @override
  void dispose() {
    final staged = _staged;
    if (staged != null && _phase != _Phase.done) {
      _backup.restore?.discard(staged); // never leave decrypted files behind
    }
    super.dispose();
  }

  Future<void> _choose(BackupInfo info) async {
    final controller = _backup;
    setState(() {
      _info = info;
      _error = null;
    });
    // This phone may not hold the backup key yet.
    try {
      final state = await controller.keys!.state(controller.userId!);
      if (state != KeyState.ready) {
        if (state == KeyState.notSetUp) {
          setState(() => _error = BackupStrings.problem(BackupProblem.recoveryNotSetUp));
          return;
        }
        if (!mounted) return;
        if (!await showRecoveryUnlockDialog(context)) return;
      }
    } on BackupException catch (e) {
      setState(() => _error = BackupStrings.problem(e.problem));
      return;
    }
    setState(() => _phase = _Phase.loading);
    try {
      final staged = await controller.restore!.stage(controller.userId!, info);
      final plan = await controller.restore!.plan(staged, _mode);
      if (!mounted) return;
      setState(() {
        _staged = staged;
        _plan = plan;
        _phase = _Phase.review;
      });
    } on BackupException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = BackupStrings.problem(e.problem, detail: e.detail);
        _phase = _Phase.pick;
      });
    }
  }

  Future<void> _setMode(RestoreMode mode) async {
    final plan = await _backup.restore!.plan(_staged!, mode);
    if (!mounted) return;
    setState(() {
      _mode = mode;
      _plan = plan;
    });
  }

  Future<void> _apply() async {
    final controller = _backup;
    final plan = _plan!;
    final okay = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(_mode == RestoreMode.replace ? 'Replace notes on this phone?' : 'Restore this backup?'),
        content: Text(_summary(plan, confirm: true)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Restore')),
        ],
      ),
    );
    if (okay != true || !mounted) return;
    setState(() => _phase = _Phase.applying);

    // Before replacing, keep a restore point of what is here now.
    if (_mode == RestoreMode.replace && plan.changesAnything) {
      final outcome = await controller.service!.backUp(manual: true);
      final safe = outcome == BackupOutcome.done || outcome == BackupOutcome.upToDate;
      if (!safe && mounted) {
        final go = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Couldn\'t back up this phone first'),
            content: const Text(
                'Text that is replaced is still saved in each note\'s Version History, and '
                'notes that are removed go to Recently Deleted. Continue anyway?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continue')),
            ],
          ),
        );
        if (go != true) {
          if (mounted) setState(() => _phase = _Phase.review);
          return;
        }
      }
    }
    try {
      final result = await controller.restore!.apply(controller.userId!, _staged!, plan);
      if (!mounted) return;
      final notes = context.read<NotesProvider>();
      await notes.loadPreferences(); // theme and view settings from the backup
      notes.syncNow(); // the normal sync takes it from here
      setState(() {
        _result = result;
        _staged = null;
        _phase = _Phase.done;
      });
    } on BackupException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = BackupStrings.problem(e.problem);
        _phase = _Phase.review;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'The restore did not finish. Nothing was removed. You can run it again '
            'and nothing will be duplicated.';
        _phase = _Phase.review;
      });
    }
  }

  String _summary(RestorePlan p, {bool confirm = false}) {
    final lines = <String>[
      if (p.toAdd > 0) '• ${p.toAdd} notes will be added',
      if (p.toUpdate > 0) '• ${p.toUpdate} older notes will be updated from the backup',
      if (p.mode == RestoreMode.replace && p.newerHere > 0)
        '• ${p.newerHere} notes that are NEWER on this phone will be replaced by the older backup copy',
      if (p.mode == RestoreMode.merge && p.newerHere > 0)
        '• ${p.newerHere} notes are newer on this phone and will be kept as they are '
            '(the backup copy is saved in their Version History)',
      if (p.toTrash > 0) '• ${p.toTrash} notes that are not in the backup will move to Recently Deleted',
      if (p.unchanged > 0) '• ${p.unchanged} notes are already the same',
      if (!p.changesAnything && p.newerHere == 0) 'Nothing needs to change.',
    ];
    if (confirm) {
      lines.add('\nReplaced text is saved in Version History first. Nothing is permanently deleted.');
    }
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final secondary = AppTheme.getTextSecondaryColor(context);
    final restore = context.watch<BackupController>().restore;
    final busy = _phase == _Phase.loading || _phase == _Phase.applying;

    Widget body;
    switch (_phase) {
      case _Phase.pick:
        final list = context.watch<BackupController>().service?.history.where((b) => b.isComplete).toList() ?? [];
        body = ListView(padding: const EdgeInsets.all(16), children: [
          Text('Choose a backup', style: TextStyle(color: secondary)),
          const SizedBox(height: 8),
          if (_error != null) _banner(_error!, Colors.redAccent),
          if (_loadingList) const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
          if (!_loadingList && list.isEmpty)
            Padding(
                padding: const EdgeInsets.all(24),
                child: Text('No backups found for this account yet.', style: TextStyle(color: secondary))),
          for (final b in list) _BackupTile(info: b, onTap: () => _choose(b)),
        ]);
      case _Phase.loading:
        body = _progress(restore?.step ?? '');
      case _Phase.applying:
        body = _progress('apply');
      case _Phase.review:
        final plan = _plan!;
        final info = _info!;
        body = ListView(padding: const EdgeInsets.all(16), children: [
          _card([
            Text(BackupStrings.when(info.createdAt), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 6),
            Text('${info.noteCount} notes · ${info.attachmentCount} attachments · '
                '${BackupStrings.size(info.sizeBytes)}'
                '${info.deviceName.isEmpty ? '' : ' · from ${info.deviceName}'}',
                style: TextStyle(color: secondary)),
            const SizedBox(height: 6),
            const Text('Downloaded, decrypted and checked. Nothing on this phone has changed yet.'),
          ]),
          const SizedBox(height: 12),
          if (_error != null) _banner(_error!, Colors.redAccent),
          RadioGroup<RestoreMode>(
            groupValue: _mode,
            onChanged: (v) => _setMode(v!),
            child: const Column(children: [
              RadioListTile<RestoreMode>(
                value: RestoreMode.merge,
                title: Text('Merge (recommended)'),
                subtitle: Text('Adds missing notes and updates older ones. Newer notes on this phone are kept.'),
              ),
              RadioListTile<RestoreMode>(
                value: RestoreMode.replace,
                title: Text('Replace'),
                subtitle: Text('Makes this phone match the backup. Other notes move to Recently Deleted.'),
              ),
            ]),
          ),
          const SizedBox(height: 8),
          _card([Text(_summary(plan), style: const TextStyle(height: 1.5))]),
          if (plan.newerHere > 0) ...[
            const SizedBox(height: 12),
            _banner('${plan.newerHere} notes on this phone are newer than this backup.', Colors.orange),
          ],
          const SizedBox(height: 16),
          FilledButton(
              onPressed: plan.changesAnything || plan.newerHere > 0 ? _apply : null,
              child: const Text('Restore')),
        ]);
      case _Phase.done:
        final r = _result!;
        body = ListView(padding: const EdgeInsets.all(24), children: [
          const Icon(Icons.check_circle, size: 56, color: Colors.green),
          const SizedBox(height: 12),
          const Center(child: Text('Restore completed', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold))),
          const SizedBox(height: 16),
          _card([
            Text('${r.added} notes added\n${r.updated} updated\n${r.keptNewer} kept (newer on this phone)\n'
                '${r.movedToTrash} moved to Recently Deleted\n${r.unchanged} already the same\n'
                '${r.filesRestored} attachments restored',
                style: const TextStyle(height: 1.6)),
          ]),
          const SizedBox(height: 12),
          if (r.waitingForServer > 0)
            _banner('Saved on this phone. It will sync when you are online.', Colors.orange)
          else
            Text('Syncing with your account now. Check Sync Status for progress.', style: TextStyle(color: secondary)),
          const SizedBox(height: 20),
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
        ]);
    }

    return PopScope(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: AppTheme.getBackgroundColor(context),
        appBar: AppBar(
          title: const Text('Restore backup'),
          backgroundColor: AppTheme.getBackgroundColor(context),
          elevation: 0,
        ),
        body: SafeArea(child: body),
      ),
    );
  }

  Widget _progress(String step) {
    final text = {
      'download': 'Downloading backup…',
      'decrypt': 'Decrypting on this phone…',
      'verify': 'Checking the backup…',
      'files': 'Restoring attachments…',
      'apply': 'Restoring notes…',
    }[step] ??
        'Working…';
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 16),
        Text(text),
        const SizedBox(height: 4),
        const Text('Please keep the app open.', style: TextStyle(fontSize: 12)),
      ]),
    );
  }

  Widget _card(List<Widget> children) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: AppTheme.getCardColor(context), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );

  Widget _banner(String text, Color color) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
        child: Text(text, style: TextStyle(color: AppTheme.getTextPrimaryColor(context), height: 1.4)),
      );
}

/// One backup in a list.
class _BackupTile extends StatelessWidget {
  const _BackupTile({required this.info, required this.onTap});
  final BackupInfo info;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
        color: AppTheme.getCardColor(context),
        elevation: 0,
        child: ListTile(
          leading: const Icon(Icons.backup_outlined),
          title: Text(BackupStrings.when(info.createdAt)),
          subtitle: Text('${info.noteCount} notes · ${info.attachmentCount} attachments · '
              '${BackupStrings.size(info.sizeBytes)}'
              '${info.deviceName.isEmpty ? '' : '\n${info.deviceName}'}'),
          isThreeLine: info.deviceName.isNotEmpty,
          trailing: const Icon(Icons.chevron_right),
          onTap: onTap,
        ),
      );
}
