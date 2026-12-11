import 'package:flutter/foundation.dart';
import '../providers/notes_provider.dart';
import 'backup_background.dart';
import 'backup_keys.dart';
import 'backup_models.dart';
import 'backup_service.dart';
import 'backup_stack.dart';
import 'restore_service.dart';

/// Holds the backup parts for the signed-in account, so screens can reach them
/// with Provider. Created once; [attach] and [detach] follow sign-in/out.
class BackupController extends ChangeNotifier {
  /// [stackFactory], [scheduleBackground] are replaced in tests.
  BackupController({
    Future<BackupStack> Function(String uid)? stackFactory,
    this.scheduleBackground = true,
  }) : _stackFactory = stackFactory ?? BackupStack.forUser;

  final Future<BackupStack> Function(String uid) _stackFactory;
  final bool scheduleBackground;

  BackupStack? _stack;
  NotesProvider? _notes;
  String? _uid;
  KeyState? _keyState;
  bool _keyChecking = false;
  BackupProblem? _keyProblem;

  String? get userId => _uid;
  BackupService? get service => _stack?.service;
  RestoreService? get restore => _stack?.restore;
  BackupKeyManager? get keys => _stack?.keys;
  bool get isAttached => _stack != null;

  /// Null until checked (or when offline and the phone has no key).
  KeyState? get keyState => _keyState;
  bool get keyChecking => _keyChecking;
  BackupProblem? get keyProblem => _keyProblem;

  Future<void> attach(String uid, NotesProvider notes) async {
    if (_uid == uid && _stack != null) return;
    detach();
    _uid = uid;
    _notes = notes;
    final stack = await _stackFactory(uid);
    if (_uid != uid) {
      stack.dispose();
      return;
    }
    _stack = stack;
    stack.service.addListener(notifyListeners);
    stack.restore.addListener(notifyListeners);
    notes.addListener(_onNotesChanged);
    notifyListeners();
    await refreshKeyState();
    if (scheduleBackground) await BackupBackground.schedule();
    await stack.service.refreshHistory();
    if (scheduleBackground) await BackupBackground.runIfDue(stack.service);
  }

  void _onNotesChanged() => _stack?.service.onDataChanged();

  void detach() {
    _notes?.removeListener(_onNotesChanged);
    _stack?.service.removeListener(notifyListeners);
    _stack?.restore.removeListener(notifyListeners);
    _stack?.service.stop();
    _stack?.dispose();
    _stack = null;
    _uid = null;
    _keyState = null;
    if (scheduleBackground) BackupBackground.cancel();
    notifyListeners();
  }

  Future<void> refreshKeyState() async {
    final stack = _stack;
    final uid = _uid;
    if (stack == null || uid == null) return;
    _keyChecking = true;
    _keyProblem = null;
    notifyListeners();
    try {
      _keyState = await stack.keys.state(uid);
    } on BackupException catch (e) {
      _keyProblem = e.problem;
    }
    _keyChecking = false;
    notifyListeners();
  }

  @override
  void dispose() {
    detach();
    super.dispose();
  }
}
