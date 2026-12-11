/// Undo and redo for an editor, by remembering what it looked like.
///
/// Call [record] with the editor's state after every change. Changes that
/// belong together, such as typing one word, are given the same `group` and
/// become one step. The history lives only while the editor is open; saved
/// versions of a note are a separate thing.
class EditHistory<T> {
  EditHistory(
    T initial, {
    this.limit = 200,
    this.groupWindow = const Duration(milliseconds: 1500),
    bool Function(T a, T b)? same,
  })  : _current = initial,
        _same = same ?? ((a, b) => a == b);

  /// Most steps remembered.
  final int limit;

  /// Typing stops being one step after a pause this long.
  final Duration groupWindow;
  final bool Function(T a, T b) _same;

  final List<T> _undo = [];
  final List<T> _redo = [];
  T _current;
  String? _lastGroup;
  DateTime? _lastTime;

  T get current => _current;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// Notes the editor's new [state].
  ///
  /// With a [group], a change made soon after another change of the same group
  /// joins that step instead of starting a new one. [endGroup] closes the
  /// group after this change, for example after a space is typed.
  void record(T state, {String? group, bool endGroup = false, DateTime? now}) {
    now ??= DateTime.now();
    if (_same(state, _current)) {
      // Nothing to undo, but keep details such as the cursor position.
      _current = state;
      return;
    }
    final joinsLastStep = group != null &&
        group == _lastGroup &&
        _lastTime != null &&
        now.difference(_lastTime!) <= groupWindow &&
        _undo.isNotEmpty;
    if (!joinsLastStep) {
      _undo.add(_current);
      if (_undo.length > limit) _undo.removeAt(0);
    }
    _current = state;
    _redo.clear(); // a new change ends the redo path
    _lastGroup = endGroup ? null : group;
    _lastTime = now;
  }

  /// The state before the last step, or null if there is nothing to undo.
  T? undo() {
    if (_undo.isEmpty) return null;
    _redo.add(_current);
    _current = _undo.removeLast();
    _lastGroup = null;
    return _current;
  }

  /// The state after the step that was undone, or null if there is none.
  T? redo() {
    if (_redo.isEmpty) return null;
    _undo.add(_current);
    _current = _redo.removeLast();
    _lastGroup = null;
    return _current;
  }
}

/// How a change to a piece of text should be grouped for undo.
class TextEditKind {
  /// Changes with the same group (typing, or deleting) join into one step.
  /// Null means the change is a step of its own: a paste, a cut, a replaced
  /// selection, or any change of more than one character.
  final String? group;

  /// True when the group should end after this change, for example after a
  /// space, so that undo removes one word at a time.
  final bool endGroup;
  const TextEditKind(this.group, {this.endGroup = false});
}

/// Works out what kind of edit turned [before] into [after].
TextEditKind classifyTextEdit(String before, String after) {
  final span = changedSpan(before, after);
  final removed = before.length - span.prefix - span.suffix;
  final inserted = after.length - span.prefix - span.suffix;
  if (removed == 0 && inserted == 1) {
    final char = after.substring(span.prefix, span.prefix + 1);
    return TextEditKind('type', endGroup: char.trim().isEmpty);
  }
  if (removed == 1 && inserted == 0) return const TextEditKind('delete');
  return const TextEditKind(null);
}

/// The part that is the same at the start and at the end of two texts.
({int prefix, int suffix}) changedSpan(String a, String b) {
  final shortest = a.length < b.length ? a.length : b.length;
  var prefix = 0;
  while (prefix < shortest && a.codeUnitAt(prefix) == b.codeUnitAt(prefix)) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < shortest - prefix &&
      a.codeUnitAt(a.length - 1 - suffix) == b.codeUnitAt(b.length - 1 - suffix)) {
    suffix++;
  }
  return (prefix: prefix, suffix: suffix);
}

/// Where the cursor belongs after [from] was changed into [to] by undo or
/// redo: at the end of the part that changed.
int cursorAfterChange(String from, String to) =>
    to.length - changedSpan(from, to).suffix;
