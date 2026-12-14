import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/app_lock_service.dart';

/// Decides when the whole app is locked.
///
/// The app locks when it starts, and when it comes back after being in the
/// background for at least [delay].
class AppLock extends ChangeNotifier with WidgetsBindingObserver {
  AppLock({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static final AppLock instance = AppLock();

  static const delays = [
    Duration.zero,
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];
  static const _enabledKey = 'lock_app_enabled';
  static const _delayKey = 'lock_app_delay_seconds';
  static const _channel = MethodChannel('smartnotes/privacy');

  final DateTime Function() _now;
  bool _enabled = false;
  Duration _delay = const Duration(minutes: 1);
  bool _locked = false;
  bool _obscured = false;
  bool _foreground = true;
  bool _promptPending = false;
  DateTime? _leftAt;
  Completer<void>? _waiting;

  bool get enabled => _enabled;
  Duration get delay => _delay;
  bool get locked => _locked;

  /// Hide the content, e.g. in the app switcher, without asking to unlock.
  bool get obscured => _obscured;

  /// Call before runApp so no note is ever drawn before the lock.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(_enabledKey) ?? false;
    _delay = Duration(seconds: prefs.getInt(_delayKey) ?? 60);
    if (_enabled) {
      _lock();
      // Not awaited: a slow native call must never delay the app's start.
      unawaited(_hideInRecents(true));
    }
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    if (!value) {
      _obscured = false;
      _release();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, value);
    notifyListeners();
    unawaited(_hideInRecents(value));
  }

  Future<void> setDelay(Duration value) async {
    _delay = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_delayKey, value.inSeconds);
    notifyListeners();
  }

  void unlock() {
    _release();
    notifyListeners();
  }

  /// Completes at once when the app isn't locked.
  Future<void> get whenUnlocked =>
      _locked ? (_waiting ??= Completer<void>()).future : Future.value();

  /// True once each time the lock screen should ask for Face ID or a
  /// fingerprint by itself. Cancelling doesn't bring the prompt straight back.
  bool takeBiometricPrompt() {
    if (!_locked || !_promptPending || !_foreground) return false;
    _promptPending = false;
    return true;
  }

  void _lock() {
    _locked = true;
    _promptPending = true;
  }

  void _release() {
    _locked = false;
    _promptPending = false;
    _leftAt = null;
    _waiting?.complete();
    _waiting = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_enabled) return;
    switch (state) {
      case AppLifecycleState.resumed:
        final left = _leftAt;
        _leftAt = null;
        if (left != null && !_locked) {
          final away = _now().difference(left);
          // Negative means the clock was moved back.
          if (away.isNegative || away >= _delay) _lock();
        }
        _obscured = false;
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
        if (!AppLockService.authenticating) _obscured = true;
      case AppLifecycleState.paused:
        // Only "paused" counts as leaving: a system prompt makes the app
        // inactive, and "hidden" is also passed on the way back.
        _leftAt ??= _now();
        _obscured = true;
        if (_locked) {
          _promptPending = true;
        } else if (_delay == Duration.zero) {
          _lock();
        }
      case AppLifecycleState.detached:
        break;
    }
    notifyListeners();
  }

  /// Back must not move around the pages behind the lock screen.
  @override
  Future<bool> didPopRoute() async {
    if (!_locked) return false;
    unawaited(SystemNavigator.pop());
    return true;
  }

  /// Android takes its app-switcher picture natively.
  Future<void> _hideInRecents(bool hide) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod('hideInRecents', hide);
    } catch (e) {
      debugPrint('AppLock: could not change the recents preview: ${e.runtimeType}');
    }
  }
}
