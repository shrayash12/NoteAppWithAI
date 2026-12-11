import 'dart:async';
import 'dart:io' show InternetAddress, SocketException;
import 'package:flutter/foundation.dart';

/// Whether the phone can reach the internet.
///
/// This only says the network looks usable. It is never used to claim a note
/// was synced: that needs the cloud's own confirmation.
class NetworkMonitor extends ChangeNotifier {
  NetworkMonitor({
    Future<bool> Function()? probe,
    this.interval = const Duration(seconds: 15),
  }) : _probe = probe ?? _lookup;

  final Future<bool> Function() _probe;
  final Duration interval;
  bool? _online;
  Timer? _timer;
  bool _checking = false;

  /// True online, false offline, null before the first check.
  bool? get isOnline => _online;

  static Future<bool> _lookup() async {
    if (kIsWeb) return true;
    try {
      final result = await InternetAddress.lookup('firestore.googleapis.com')
          .timeout(const Duration(seconds: 4));
      return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    }
  }

  /// Starts checking now, and again every [interval].
  void start() {
    _timer?.cancel();
    unawaited(check());
    _timer = Timer.periodic(interval, (_) => check());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Checks now. Call when the app returns to the foreground.
  Future<bool?> check() async {
    if (_checking) return _online;
    _checking = true;
    try {
      report(await _probe());
    } catch (_) {
      report(false);
    } finally {
      _checking = false;
    }
    return _online;
  }

  /// Records what is known, for example that the cloud just answered.
  void report(bool online) {
    if (_online == online) return;
    _online = online;
    notifyListeners();
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
