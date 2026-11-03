import 'package:flutter/foundation.dart';
import 'package:quick_actions/quick_actions.dart';

/// Decides *when* a tapped shortcut may run. It has no plugin dependency so it
/// can be unit-tested.
///
/// A shortcut tapped before the app can show it (cold start, splash, login) is
/// kept as a single pending action and runs once a handler attaches.
class ShortcutRouter {
  ShortcutRouter({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const newNote = 'new_note';
  static const voiceNote = 'voice_note';
  static const scanDocument = 'scan_document';
  static const aiAssistant = 'ai_assistant';
  static const supportedIds = {newNote, voiceNote, scanDocument, aiAssistant};

  static const pendingTtl = Duration(minutes: 5);
  static const duplicateWindow = Duration(seconds: 1);

  final DateTime Function() _now;
  void Function(String id)? _handler;
  String? _pendingId;
  DateTime? _pendingAt;
  String? _lastId;
  DateTime? _lastAt;

  bool get hasPending => _pendingId != null;

  /// Returns false when the identifier is unknown and was ignored.
  bool submit(String? id) {
    if (id == null || !supportedIds.contains(id)) {
      debugPrint('ShortcutRouter: ignoring unknown shortcut "$id"');
      return false;
    }
    _pendingId = id;
    _pendingAt = _now();
    _drain();
    return true;
  }

  void attach(void Function(String id) handler) {
    _handler = handler;
    _drain();
  }

  void detach(void Function(String id) handler) {
    if (identical(_handler, handler)) _handler = null;
  }

  void _drain() {
    final handler = _handler;
    final id = _pendingId;
    if (handler == null || id == null) return;

    final now = _now();
    _pendingId = null;
    final pendingAt = _pendingAt;
    _pendingAt = null;

    if (pendingAt != null && now.difference(pendingAt) > pendingTtl) return;
    final lastAt = _lastAt;
    if (id == _lastId &&
        lastAt != null &&
        now.difference(lastAt) < duplicateWindow) {
      return;
    }

    _lastId = id;
    _lastAt = now;
    handler(id);
  }
}

/// Registers the launcher shortcuts and forwards taps to [router].
class ShortcutService {
  ShortcutService._();

  static final ShortcutService instance = ShortcutService._();

  final ShortcutRouter router = ShortcutRouter();

  Future<void> initialize() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    try {
      const quickActions = QuickActions();
      await quickActions.initialize(router.submit);
      await quickActions.setShortcutItems(const [
        ShortcutItem(
          type: ShortcutRouter.newNote,
          localizedTitle: 'New Note',
          icon: 'ic_shortcut_note',
        ),
        ShortcutItem(
          type: ShortcutRouter.voiceNote,
          localizedTitle: 'Voice Note',
          icon: 'ic_shortcut_mic',
        ),
        ShortcutItem(
          type: ShortcutRouter.scanDocument,
          localizedTitle: 'Scan Document',
          icon: 'ic_shortcut_scan',
        ),
        ShortcutItem(
          type: ShortcutRouter.aiAssistant,
          localizedTitle: 'AI Assistant',
          icon: 'ic_shortcut_ai',
        ),
      ]);
    } catch (e) {
      debugPrint('ShortcutService: could not set up app shortcuts: $e');
    }
  }
}
