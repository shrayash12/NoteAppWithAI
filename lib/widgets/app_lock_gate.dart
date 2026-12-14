import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/app_localizations.dart';
import '../providers/notes_provider.dart';
import '../services/app_lock.dart';
import '../theme/app_theme.dart';
import '../utils/app_lock_service.dart';
import 'lock_bottom_sheet.dart';

/// What the lock screen needs from the rest of the app.
class AppLockActions {
  final GlobalKey<NavigatorState>? navigatorKey;
  const AppLockActions([this.navigatorKey]);

  Future<bool> biometricEnabled() async =>
      (await SharedPreferences.getInstance()).getBool('biometric') ?? true;

  Future<bool> biometric(String reason) =>
      AppLockService.authenticateWithBiometric(reason: reason);

  Future<bool> deviceAuth(String reason) =>
      AppLockService.authenticateWithDevice(reason: reason);

  /// A forgotten PIN can be reset by signing out when there's an account to
  /// sign back in to. Otherwise the phone's passcode has to do.
  bool canSignOut(BuildContext context) =>
      !context.read<NotesProvider>().isGuestMode &&
      FirebaseAuth.instance.currentUser != null;

  Future<void> signOut(BuildContext context) async {
    navigatorKey?.currentState?.popUntil((r) => r.isFirst);
    try {
      await GoogleSignIn.instance.signOut();
    } catch (_) {
      // Not signed in with Google.
    }
    await FirebaseAuth.instance.signOut();
  }

  /// Turns both locks off and forgets the PIN.
  Future<void> resetLocks(BuildContext context, AppLock lock) async {
    final notes = context.read<NotesProvider>();
    await AppLockService.clearPin();
    await notes.setAppLock(false);
    await lock.setEnabled(false);
  }
}

/// Sits above every page. While locked, the pages stay alive (an open editor
/// keeps its text) but can't be seen, touched or typed into.
class AppLockGate extends StatelessWidget {
  final AppLock lock;
  final AppLockActions actions;
  final Widget child;
  const AppLockGate({
    super.key,
    required this.lock,
    this.actions = const AppLockActions(),
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: lock,
      builder: (context, _) => Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            excluding: lock.locked,
            child: Offstage(
              offstage: lock.locked,
              child: TickerMode(enabled: !lock.locked, child: child),
            ),
          ),
          if (lock.locked) _LockScreen(lock: lock, actions: actions),
          if (lock.obscured && !lock.locked)
            ColoredBox(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: const Center(
                child: Icon(Icons.lock_outline, size: 56, color: AppTheme.primaryPurple),
              ),
            ),
        ],
      ),
    );
  }
}

class _LockScreen extends StatefulWidget {
  final AppLock lock;
  final AppLockActions actions;
  const _LockScreen({required this.lock, required this.actions});

  @override
  State<_LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<_LockScreen> {
  bool? _biometric;
  bool _confirmingSignOut = false;

  @override
  void initState() {
    super.initState();
    widget.lock.addListener(_maybePrompt);
    widget.actions.biometricEnabled().then((value) {
      if (!mounted) return;
      setState(() => _biometric = value);
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybePrompt());
    });
  }

  @override
  void dispose() {
    widget.lock.removeListener(_maybePrompt);
    super.dispose();
  }

  Future<void> _maybePrompt() async {
    if (!mounted || _biometric != true || !widget.lock.takeBiometricPrompt()) return;
    final reason = AppLocalizations.of(context).appLockReason;
    if (await widget.actions.biometric(reason) && mounted) widget.lock.unlock();
  }

  Future<void> _forgot() async {
    final actions = widget.actions;
    if (actions.canSignOut(context)) {
      setState(() => _confirmingSignOut = true);
      return;
    }
    final reason = AppLocalizations.of(context).appLockReason;
    if (await actions.deviceAuth(reason) && mounted) {
      await actions.resetLocks(context, widget.lock);
    }
  }

  Future<void> _signOut() async {
    final actions = widget.actions;
    // Sign out first, so no note is shown when the lock is removed.
    await actions.signOut(context);
    if (mounted) await actions.resetLocks(context, widget.lock);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: _confirmingSignOut
                ? Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(l10n.appLockResetSignOut, textAlign: TextAlign.center),
                        const SizedBox(height: 20),
                        FilledButton(onPressed: _signOut, child: Text(l10n.appLockSignOut)),
                        TextButton(
                          onPressed: () => setState(() => _confirmingSignOut = false),
                          child: Text(l10n.cancel),
                        ),
                      ],
                    ),
                  )
                : LockBottomSheet(
                    title: l10n.appLockLocked,
                    biometricEnabled: _biometric ?? false,
                    autoPrompt: false,
                    showHandle: false,
                    onUnlocked: widget.lock.unlock,
                    footer: TextButton(onPressed: _forgot, child: Text(l10n.appLockForgot)),
                  ),
          ),
        ),
      ),
    );
  }
}
