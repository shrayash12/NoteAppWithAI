import 'package:flutter/foundation.dart';

sealed class WidgetAction {
  const WidgetAction();
}

class NewNoteAction extends WidgetAction {
  const NewNoteAction();
}

class OpenNoteAction extends WidgetAction {
  const OpenNoteAction(this.noteId);
  final String noteId;
}

/// Turns widget links (smartnotes://new-note, smartnotes://note/<id>) into
/// actions and holds one until the main screen can show it. No plugin
/// dependency, so it can be unit-tested.
class WidgetLinkRouter {
  WidgetLinkRouter({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const scheme = 'smartnotes';
  static const pendingTtl = Duration(minutes: 5);
  static const duplicateWindow = Duration(seconds: 1);

  final DateTime Function() _now;
  void Function(WidgetAction action)? _handler;
  WidgetAction? _pending;
  DateTime? _pendingAt;
  String? _lastKey;
  DateTime? _lastAt;

  bool get hasPending => _pending != null;

  /// Returns null for links that aren't a widget action (for example the
  /// plain "open the app" link), so they just launch the app.
  static WidgetAction? parse(Uri? uri) {
    if (uri == null || uri.scheme != scheme) return null;
    switch (uri.host) {
      case 'new-note':
        return const NewNoteAction();
      case 'note':
        final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        if (segments.length != 1) return null;
        return OpenNoteAction(segments.first);
      default:
        return null;
    }
  }

  /// Returns false when the link isn't a known widget action.
  bool submitUri(Uri? uri) {
    final action = parse(uri);
    if (action == null) {
      debugPrint('WidgetLinkRouter: ignoring link');
      return false;
    }
    _pending = action;
    _pendingAt = _now();
    _drain();
    return true;
  }

  void attach(void Function(WidgetAction action) handler) {
    _handler = handler;
    _drain();
  }

  void detach(void Function(WidgetAction action) handler) {
    if (identical(_handler, handler)) _handler = null;
  }

  static String _key(WidgetAction a) => switch (a) {
        NewNoteAction() => 'new-note',
        OpenNoteAction(:final noteId) => 'note:$noteId',
      };

  void _drain() {
    final handler = _handler;
    final action = _pending;
    if (handler == null || action == null) return;

    final now = _now();
    final pendingAt = _pendingAt;
    _pending = null;
    _pendingAt = null;

    if (pendingAt != null && now.difference(pendingAt) > pendingTtl) return;
    final key = _key(action);
    final lastAt = _lastAt;
    if (key == _lastKey &&
        lastAt != null &&
        now.difference(lastAt) < duplicateWindow) {
      return;
    }

    _lastKey = key;
    _lastAt = now;
    handler(action);
  }
}
