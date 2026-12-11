import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import '../backup/backup_controller.dart';
import '../backup/backup_keys.dart';
import '../backup/backup_models.dart';
import '../backup/backup_strings.dart';
import '../theme/app_theme.dart';

/// Making a recovery key, or replacing the current one.
///
/// Nothing is saved until the person has typed the key back correctly, so
/// leaving half way changes nothing.
class RecoveryKeyScreen extends StatefulWidget {
  const RecoveryKeyScreen({super.key, this.replacing = false});

  /// True to replace the current key. The old key keeps working until the new
  /// one is confirmed.
  final bool replacing;

  @override
  State<RecoveryKeyScreen> createState() => _RecoveryKeyScreenState();
}

enum _Step { intro, show, confirm, done }

class _RecoveryKeyScreenState extends State<RecoveryKeyScreen> {
  _Step _step = _Step.intro;
  PendingRecoveryKey? _pending;
  bool _saved = false;
  bool _busy = false;
  String? _error;
  final _typed = TextEditingController();
  Timer? _clipboardTimer;
  String? _copied;

  @override
  void dispose() {
    _typed.dispose();
    _clipboardTimer?.cancel();
    super.dispose();
  }

  BackupController get _backup => context.read<BackupController>();
  String get _uid => _backup.userId!;

  Future<void> _generate() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final keys = _backup.keys!;
      final pending =
          widget.replacing ? await keys.beginReplace(_uid) : await keys.beginSetup(_uid);
      setState(() {
        _pending = pending;
        _step = _Step.show;
      });
    } on BackupException catch (e) {
      setState(() => _error = BackupStrings.problem(e.problem, detail: e.detail));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final keys = _backup.keys!;
      if (widget.replacing) {
        await keys.confirmReplace(_uid, _pending!, _typed.text);
      } else {
        await keys.confirmSetup(_uid, _pending!, _typed.text);
      }
      await _backup.refreshKeyState();
      _pending = null; // the key is no longer held by the app
      _typed.clear();
      setState(() => _step = _Step.done);
    } on BackupException catch (e) {
      setState(() => _error = BackupStrings.problem(e.problem, detail: e.detail));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy() async {
    final text = _pending!.text;
    await Clipboard.setData(ClipboardData(text: text));
    _copied = text;
    // Take it off the clipboard again after a minute, if nothing else is there.
    _clipboardTimer?.cancel();
    _clipboardTimer = Timer(const Duration(seconds: 60), () async {
      final now = await Clipboard.getData(Clipboard.kTextPlain);
      if (now?.text == _copied) await Clipboard.setData(const ClipboardData(text: ''));
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Copied. It is removed from the clipboard in 1 minute.')));
    }
  }

  Future<bool> _confirmLeave() async {
    if (_step == _Step.intro || _step == _Step.done) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Leave without finishing?'),
        content: const Text(
            'This key has not been saved yet, so nothing was changed. '
            'You will get a different key next time.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Stay')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Leave')),
        ],
      ),
    );
    return leave ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final primary = AppTheme.getTextPrimaryColor(context);
    final secondary = AppTheme.getTextSecondaryColor(context);
    final card = AppTheme.getCardColor(context);

    Widget body;
    switch (_step) {
      case _Step.intro:
        body = _column([
          Icon(Icons.vpn_key_outlined, size: 48, color: AppTheme.accentColor(0)),
          const SizedBox(height: 16),
          Text(widget.replacing ? 'Replace your recovery key' : 'Protect your backups',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: primary)),
          const SizedBox(height: 12),
          Text(
              'Your backups are encrypted on this phone before they are uploaded. '
              'The recovery key is the only way to open them on a new phone.',
              style: TextStyle(color: secondary, height: 1.4)),
          const SizedBox(height: 12),
          _warning(BackupStrings.lostKeyWarning),
          if (widget.replacing) ...[
            const SizedBox(height: 12),
            Text('Your old key keeps working until you finish these steps. '
                'After that it stops working.',
                style: TextStyle(color: secondary, height: 1.4)),
          ],
          const SizedBox(height: 24),
          FilledButton(
              onPressed: _busy ? null : _generate,
              child: _busy ? const _Spinner() : const Text('Create recovery key')),
        ]);
      case _Step.show:
        body = _column([
          Text('Your recovery key',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: primary)),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(12)),
            child: SelectableText(
              _lines(_pending!.text),
              style: TextStyle(
                  fontFamily: 'monospace', fontSize: 18, height: 1.8, color: primary, letterSpacing: 1),
            ),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
                child: OutlinedButton.icon(
                    onPressed: _copy, icon: const Icon(Icons.copy), label: const Text('Copy'))),
            const SizedBox(width: 12),
            Expanded(
                child: OutlinedButton.icon(
                    onPressed: () => SharePlus.instance.share(ShareParams(text: _pending!.text, subject: 'SmartNotes recovery key')),
                    icon: const Icon(Icons.ios_share),
                    label: const Text('Save…'))),
          ]),
          const SizedBox(height: 8),
          Text('"Save…" opens the share sheet: choose a password manager or a secure note. '
              'Don\'t send it by email or message.',
              style: TextStyle(color: secondary, fontSize: 12)),
          const SizedBox(height: 16),
          _warning(BackupStrings.lostKeyWarning),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _saved,
            onChanged: (v) => setState(() => _saved = v ?? false),
            title: const Text('I saved my recovery key somewhere safe'),
          ),
          FilledButton(
              onPressed: _saved ? () => setState(() => _step = _Step.confirm) : null,
              child: const Text('Continue')),
        ]);
      case _Step.confirm:
        body = _column([
          Text('Type your key to confirm',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: primary)),
          const SizedBox(height: 8),
          Text('This checks that you saved it correctly. Capital letters and dashes don\'t matter.',
              style: TextStyle(color: secondary)),
          const SizedBox(height: 16),
          TextField(
            controller: _typed,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.characters,
            keyboardType: TextInputType.visiblePassword,
            style: const TextStyle(fontFamily: 'monospace', letterSpacing: 1),
            maxLines: 3,
            minLines: 2,
            decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'XXXX-XXXX-…'),
          ),
          if (_error != null) _errorText(_error!),
          const SizedBox(height: 16),
          FilledButton(
              onPressed: _busy ? null : _confirm,
              child: _busy ? const _Spinner() : const Text('Confirm')),
          TextButton(
              onPressed: _busy ? null : () => setState(() => _step = _Step.show),
              child: const Text('Show the key again')),
        ]);
      case _Step.done:
        body = _column([
          const Icon(Icons.check_circle, size: 56, color: Colors.green),
          const SizedBox(height: 16),
          Text(widget.replacing ? 'Recovery key replaced' : 'Backups are protected',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: primary)),
          const SizedBox(height: 12),
          Text(
              widget.replacing
                  ? 'The new key works. The old key no longer opens your backups. '
                      'Your earlier backups can still be opened with the new key.'
                  : 'Recovery is set up. Your notes will now be backed up automatically.',
              style: TextStyle(color: secondary, height: 1.4)),
          const SizedBox(height: 24),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Done')),
        ]);
    }

    return PopScope(
      canPop: _step == _Step.intro || _step == _Step.done,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await _confirmLeave();
        if (leave && context.mounted) Navigator.pop(context);
      },
      child: Scaffold(
        backgroundColor: AppTheme.getBackgroundColor(context),
        appBar: AppBar(
          title: const Text('Recovery key'),
          backgroundColor: AppTheme.getBackgroundColor(context),
          elevation: 0,
        ),
        body: SafeArea(child: body),
      ),
    );
  }

  Widget _column(List<Widget> children) => SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );

  Widget _warning(String text) => Container(
        padding: const EdgeInsets.all(12),
        margin: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
            color: Colors.orange.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.warning_amber_rounded, color: Colors.orange),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: AppTheme.getTextPrimaryColor(context), height: 1.4))),
        ]),
      );

  Widget _errorText(String text) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text(text, style: const TextStyle(color: Colors.redAccent)),
      );
}

/// The key as three lines of three groups, easy to read and copy by hand.
String _lines(String key) {
  final groups = key.split('-');
  return [
    for (var i = 0; i < groups.length; i += 3) groups.skip(i).take(3).join('  '),
  ].join('\n');
}

class _Spinner extends StatelessWidget {
  const _Spinner();
  @override
  Widget build(BuildContext context) => const SizedBox(
      height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2));
}

/// Asks for the recovery key on a phone that doesn't have the backup key.
/// Returns true if it unlocked.
Future<bool> showRecoveryUnlockDialog(BuildContext context) async {
  final backup = context.read<BackupController>();
  final uid = backup.userId;
  if (uid == null) return false;
  final controller = TextEditingController();
  String? error;
  var busy = false;
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => AlertDialog(
        title: const Text('Enter your recovery key'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('This phone can\'t open your backups yet. Type the recovery key you saved.'),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.characters,
            keyboardType: TextInputType.visiblePassword,
            style: const TextStyle(fontFamily: 'monospace'),
            maxLines: 3,
            minLines: 2,
            decoration: const InputDecoration(border: OutlineInputBorder()),
          ),
          if (error != null)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(error!, style: const TextStyle(color: Colors.redAccent, fontSize: 13))),
          const SizedBox(height: 8),
          const Text('Signing in is separate: this key only opens backups.',
              style: TextStyle(fontSize: 12)),
        ]),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(
            onPressed: busy
                ? null
                : () async {
                    setState(() {
                      busy = true;
                      error = null;
                    });
                    try {
                      await backup.keys!.unlock(uid, controller.text);
                      if (c.mounted) Navigator.pop(c, true);
                    } on BackupException catch (e) {
                      setState(() {
                        busy = false;
                        error = BackupStrings.problem(e.problem, detail: e.detail);
                      });
                    }
                  },
            child: busy
                ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Unlock'),
          ),
        ],
      ),
    ),
  );
  controller.dispose();
  if (ok == true) await backup.refreshKeyState();
  return ok == true;
}
