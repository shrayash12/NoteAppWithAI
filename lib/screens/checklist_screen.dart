import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import '../models/note.dart';
import '../utils/note_autosaver.dart';
import '../utils/edit_history.dart';
import '../utils/version_recorder.dart';
import '../models/note_version.dart';
import 'version_history_screen.dart';
import 'conflict_screen.dart';
import '../widgets/sync_status_chip.dart';
import '../models/sync_status.dart';
import '../l10n/app_localizations.dart';
import '../providers/notes_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/animated_notification.dart';

class ChecklistModal extends StatefulWidget {
  final Note? note;

  const ChecklistModal({super.key, this.note});

  @override
  State<ChecklistModal> createState() => _ChecklistModalState();
}

/// Everything in this editor that undo and redo can bring back.
class _ChecklistEditState {
  final TextEditingValue title;
  final List<ChecklistItem> items;
  final String? folderId;
  const _ChecklistEditState(this.title, this.items, this.folderId);

  static bool same(_ChecklistEditState a, _ChecklistEditState b) =>
      a.title.text == b.title.text &&
      a.folderId == b.folderId &&
      a.items.length == b.items.length &&
      Iterable<int>.generate(a.items.length).every((i) =>
          a.items[i].id == b.items[i].id &&
          a.items[i].text == b.items[i].text &&
          a.items[i].isChecked == b.items[i].isChecked);
}

class _ChecklistModalState extends State<ChecklistModal> {
  late TextEditingController _titleController;
  late TextEditingController _newItemController;
  late List<ChecklistItem> _items;
  bool _isFavorite = false;
  bool _isLocked = false;
  late final NoteAutosaver _autosave;
  late final AppLifecycleListener _lifecycle;
  final String _newId = const Uuid().v4();
  String? _selectedFolderId;
  DateTime? _reminderDateTime;
  late final EditHistory<_ChecklistEditState> _history;
  late final VersionRecorder _versions;
  final ValueNotifier<int> _historyChanged = ValueNotifier(0);
  bool _applying = false; // true while undo/redo/restore changes the fields

  // Folders that users can assign notes to
  static final List<Folder> _assignableFolders = Folder.defaultFolders
      .where((f) => ['work', 'personal', 'ideas'].contains(f.id))
      .toList();

  @override
  void initState() {
    super.initState();
    final notes = context.read<NotesProvider>();
    _autosave = NoteAutosaver(
      initial: widget.note,
      draft: _draft,
      create: notes.addNote,
      update: notes.updateNote,
      delete: notes.discardNote, // an empty draft is not worth keeping in Trash
    );
    _versions = VersionRecorder(
      original: widget.note,
      capture: (note, reason) async {
        await notes.captureVersion(note, reason: reason);
      },
      policy: notes.versionPolicy,
    );
    _lifecycle = AppLifecycleListener(onInactive: _autosave.flush);
    _titleController = TextEditingController(text: widget.note?.title ?? '');
    _newItemController = TextEditingController();
    _items = widget.note?.checklistItems != null
        ? List.from(widget.note!.checklistItems!)
        : [];

    if (widget.note != null) {
      _isFavorite = widget.note!.isFavorite;
      _isLocked = widget.note!.isLocked;
      _selectedFolderId = widget.note!.folderId;
      _reminderDateTime = widget.note!.reminderDateTime;
    }
    _history = EditHistory<_ChecklistEditState>(_snapshot(), same: _ChecklistEditState.same);
    _titleController.addListener(_autosave.schedule);
    _titleController.addListener(_recordEdit);
  }

  _ChecklistEditState _snapshot() => _ChecklistEditState(
        _titleController.value,
        List.of(_items),
        _selectedFolderId,
      );

  /// Remembers the editor's current state for undo, and tells the version
  /// recorder when something really changed.
  void _recordEdit() {
    if (_applying) return;
    final before = _history.current;
    final after = _snapshot();
    String? group;
    var endGroup = false;
    if (before.title.text != after.title.text) {
      final kind = classifyTextEdit(before.title.text, after.title.text);
      group = kind.group == null ? null : 'title:${kind.group}';
      endGroup = kind.endGroup;
    }
    final couldUndo = _history.canUndo, couldRedo = _history.canRedo;
    _history.record(after, group: group, endGroup: endGroup);
    if (!_ChecklistEditState.same(before, after)) {
      _versions.noteChanged(_currentForVersion);
    }
    if (couldUndo != _history.canUndo || couldRedo != _history.canRedo) {
      _historyChanged.value++;
    }
  }

  void _show(_ChecklistEditState from, _ChecklistEditState state) {
    _applying = true;
    try {
      _titleController.value = state.title.copyWith(
        selection: TextSelection.collapsed(
            offset: cursorAfterChange(from.title.text, state.title.text)),
        composing: TextRange.empty,
      );
      _items = List.of(state.items);
      _selectedFolderId = state.folderId;
    } finally {
      _applying = false;
    }
    setState(() {});
    _historyChanged.value++;
  }

  void _undo() {
    final from = _history.current;
    final to = _history.undo();
    if (to != null) _show(from, to);
  }

  void _redo() {
    final from = _history.current;
    final to = _history.redo();
    if (to != null) _show(from, to);
  }

  Note? _currentForVersion() {
    _autosave.flush();
    return _autosave.saved;
  }

  Future<void> _saveVersionNow() async {
    final l10n = AppLocalizations.of(context);
    final note = _currentForVersion();
    if (note == null) return;
    final saved = await context.read<NotesProvider>().captureVersion(
          note,
          reason: VersionReason.manual,
        );
    if (!mounted) return;
    AnimatedNotification.show(
      context,
      type: saved == null ? NotificationType.updated : NotificationType.success,
      customMessage: saved == null ? l10n.noNewChanges : l10n.versionSaved,
    );
  }

  Future<void> _openVersionHistory() async {
    final note = _currentForVersion();
    if (note == null) return;
    final restored = await Navigator.of(context).push<Note>(
      MaterialPageRoute(builder: (_) => VersionHistoryScreen(note: note)),
    );
    if (restored == null || !mounted) return;
    // Show the restored items. This is an undoable step.
    _applying = true;
    _titleController.text =
        restored.title == 'Untitled Checklist' ? '' : restored.title;
    _items = List.of(restored.checklistItems ?? const []);
    _applying = false;
    _history.record(_snapshot());
    _historyChanged.value++;
    setState(() {});
    _autosave.flush();
  }

  // Every setState here is a possible edit; the autosaver ignores the ones
  // that didn't change the note.
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _recordEdit();
    _autosave.schedule();
  }

  @override
  void dispose() {
    _autosave.dispose();
    _historyChanged.dispose();
    _lifecycle.dispose();
    _titleController.dispose();
    _newItemController.dispose();
    super.dispose();
  }

  void _addItem() {
    final text = _newItemController.text.trim();
    if (text.isNotEmpty) {
      setState(() {
        _items.add(ChecklistItem(
          id: const Uuid().v4(),
          text: text,
          isChecked: false,
        ));
        _newItemController.clear();
      });
    }
  }

  void _toggleItem(int index) {
    setState(() {
      final item = _items[index];
      _items[index] = ChecklistItem(
        id: item.id,
        text: item.text,
        isChecked: !item.isChecked,
      );
    });
  }

  void _deleteItem(int index) {
    setState(() {
      _items.removeAt(index);
    });
  }

  Future<void> _pickReminder() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _reminderDateTime ?? DateTime.now().add(const Duration(hours: 1)),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365 * 5)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_reminderDateTime ?? DateTime.now()),
    );
    if (time == null) return;
    setState(() {
      _reminderDateTime = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    });
  }

  /// The checklist as shown now, or null while a new one is still empty.
  Note? _draft(Note? saved) {
    final title = _titleController.text;
    if (widget.note == null && title.isEmpty && _items.isEmpty) return null;
    final now = DateTime.now();
    final base = saved ??
        Note(
          id: _newId,
          title: '',
          type: NoteType.checklist,
          createdAt: now,
          updatedAt: now,
        );
    return base.copyWith(
      title: title.isEmpty ? 'Untitled Checklist' : title,
      content: '${_items.where((i) => i.isChecked).length}/${_items.length} completed',
      updatedAt: now,
      isFavorite: _isFavorite,
      isLocked: _isLocked,
      checklistItems: List.of(_items),
      folderId: _selectedFolderId,
      clearFolder: _selectedFolderId == null,
      reminderDateTime: _reminderDateTime,
      clearReminder: _reminderDateTime == null,
    );
  }

  /// Runs as the editor closes, however it was closed.
  void _finish() {
    // An item typed but not yet added still counts.
    final text = _newItemController.text.trim();
    if (text.isNotEmpty) {
      _items.add(ChecklistItem(id: const Uuid().v4(), text: text, isChecked: false));
    }
    _autosave.flush();
    _versions.finish(_autosave.saved);
    if (!_autosave.hasChanged) return;
    AnimatedNotification.show(
      context,
      type: _autosave.createdNote
          ? NotificationType.created
          : NotificationType.updated,
    );
  }

  @override
  Widget build(BuildContext context) {
    final completedCount = _items.where((i) => i.isChecked).length;
    final progress = _items.isEmpty ? 0.0 : completedCount / _items.length;

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _finish();
      },
      child: Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        decoration: BoxDecoration(
          color: AppTheme.getCardColor(context),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header with icons
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 8, 0),
              child: Row(
                children: [
                  // Checklist badge
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFFFBBF24), Color(0xFFF59E0B)],
                      ),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.check_box, size: 16, color: Colors.white),
                        SizedBox(width: 4),
                        Text(
                          'Checklist',
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  // Favorite button
                  IconButton(
                    onPressed: () => setState(() => _isFavorite = !_isFavorite),
                    icon: Icon(
                      _isFavorite ? Icons.star : Icons.star_outline,
                      color: _isFavorite ? Colors.amber : AppTheme.getIconColor(context),
                    ),
                  ),
                  // Lock button
                  IconButton(
                    onPressed: () => setState(() => _isLocked = !_isLocked),
                    icon: Icon(
                      _isLocked ? Icons.lock : Icons.lock_outline,
                      color: _isLocked ? AppTheme.primaryPurple : AppTheme.getIconColor(context),
                    ),
                  ),
                  // Close button
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, color: AppTheme.getIconColor(context)),
                  ),
                ],
              ),
            ),
            // Where this checklist is on its way to the cloud
            _SyncRow(noteId: () => _autosave.saved?.id ?? widget.note?.id),
            // Undo / redo / version history
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Builder(builder: (context) {
                final l10n = AppLocalizations.of(context);
                return ValueListenableBuilder<int>(
                  valueListenable: _historyChanged,
                  builder: (context, _, __) => Row(
                    children: [
                      IconButton(
                        onPressed: _history.canUndo ? _undo : null,
                        tooltip: l10n.undo,
                        icon: const Icon(Icons.undo),
                        color: AppTheme.getIconColor(context),
                      ),
                      IconButton(
                        onPressed: _history.canRedo ? _redo : null,
                        tooltip: l10n.redo,
                        icon: const Icon(Icons.redo),
                        color: AppTheme.getIconColor(context),
                      ),
                      const Spacer(),
                      PopupMenuButton<String>(
                        tooltip: l10n.moreOptions,
                        icon: Icon(Icons.more_vert,
                            color: AppTheme.getIconColor(context)),
                        onSelected: (value) {
                          if (value == 'history') _openVersionHistory();
                          if (value == 'save_version') _saveVersionNow();
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'history',
                            child: ListTile(
                              leading: const Icon(Icons.history),
                              title: Text(l10n.versionHistory),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          PopupMenuItem(
                            value: 'save_version',
                            child: ListTile(
                              leading: const Icon(Icons.bookmark_add_outlined),
                              title: Text(l10n.saveVersion),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              }),
            ),

            // Content area
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Title field
                    TextField(
                      controller: _titleController,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.getTextPrimaryColor(context),
                      ),
                      decoration: InputDecoration(
                        hintText: 'Checklist title...',
                        hintStyle: TextStyle(
                          color: AppTheme.getTextSecondaryColor(context),
                          fontWeight: FontWeight.w600,
                        ),
                        border: InputBorder.none,
                      ),
                    ),

                    // Progress bar
                    if (_items.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: progress,
                                backgroundColor: AppTheme.getDividerColor(context),
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  progress == 1.0 ? Colors.green : const Color(0xFFF59E0B),
                                ),
                                minHeight: 8,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            '$completedCount/${_items.length}',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.getTextSecondaryColor(context),
                            ),
                          ),
                        ],
                      ),
                    ],

                    const SizedBox(height: 16),

                    // Checklist items
                    Container(
                      decoration: BoxDecoration(
                        color: AppTheme.getSurfaceColor(context),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        children: [
                          // Existing items
                          ..._items.asMap().entries.map((entry) {
                            final index = entry.key;
                            final item = entry.value;
                            return _ChecklistItemTile(
                              item: item,
                              onToggle: () => _toggleItem(index),
                              onDelete: () => _deleteItem(index),
                            );
                          }),

                          // Add new item
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.add_circle_outline,
                                  color: AppTheme.getIconColor(context),
                                  size: 24,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: TextField(
                                    controller: _newItemController,
                                    style: const TextStyle(fontSize: 16),
                                    decoration: InputDecoration(
                                      hintText: 'Add new item...',
                                      hintStyle: TextStyle(color: AppTheme.getTextSecondaryColor(context)),
                                      border: InputBorder.none,
                                      isDense: true,
                                      contentPadding: EdgeInsets.zero,
                                    ),
                                    onSubmitted: (_) => _addItem(),
                                  ),
                                ),
                                TextButton(
                                  onPressed: _addItem,
                                  child: const Text(
                                    'Add',
                                    style: TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 20),

                    // Folder selection
                    Row(
                      children: [
                        Icon(Icons.folder_outlined, size: 20, color: AppTheme.getIconColor(context)),
                        const SizedBox(width: 8),
                        Text(
                          'Folder',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.getIconColor(context),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _FolderOption(
                            name: 'None',
                            icon: Icons.folder_off_outlined,
                            color: Colors.grey,
                            isSelected: _selectedFolderId == null,
                            onTap: () => setState(() => _selectedFolderId = null),
                          ),
                          ..._assignableFolders.map((folder) => _FolderOption(
                            name: folder.name,
                            icon: folder.icon,
                            color: folder.color,
                            isSelected: _selectedFolderId == folder.id,
                            onTap: () => setState(() => _selectedFolderId = folder.id),
                          )),
                        ],
                      ),
                    ),

                    const SizedBox(height: 20),

                    // Reminder section
                    Row(
                      children: [
                        Icon(Icons.notifications_outlined,
                            size: 20, color: AppTheme.getIconColor(context)),
                        const SizedBox(width: 8),
                        Text(
                          'Reminder',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.getIconColor(context),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (_reminderDateTime == null)
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _pickReminder,
                          icon: const Icon(Icons.add_alarm, size: 18),
                          label: const Text('Add Reminder'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.getTextSecondaryColor(context),
                            side: BorderSide(color: AppTheme.getDividerColor(context)),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      )
                    else
                      Row(
                        children: [
                          Chip(
                            avatar: const Icon(Icons.notifications_active,
                                size: 16, color: Colors.orange),
                            label: Text(
                              DateFormat('MMM d, y h:mm a').format(_reminderDateTime!),
                              style: const TextStyle(fontSize: 13),
                            ),
                            backgroundColor: Colors.orange.withOpacity(0.1),
                            side: BorderSide(color: Colors.orange.withOpacity(0.3)),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            onPressed: _pickReminder,
                            icon: Icon(Icons.edit, size: 18, color: AppTheme.getIconColor(context)),
                            tooltip: 'Edit reminder',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            onPressed: () => setState(() => _reminderDateTime = null),
                            icon: Icon(Icons.close, size: 18, color: AppTheme.getIconColor(context)),
                            tooltip: 'Remove reminder',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),

                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),

            // Changes are saved as you make them, so there is nothing to confirm.
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFFFBBF24), Color(0xFFF59E0B)],
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: ElevatedButton.icon(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.check, size: 18),
                  label: Text(AppLocalizations.of(context).done),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    foregroundColor: Colors.white,
                    shadowColor: Colors.transparent,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

class _ChecklistItemTile extends StatelessWidget {
  final ChecklistItem item;
  final VoidCallback onToggle;
  final VoidCallback onDelete;

  const _ChecklistItemTile({
    required this.item,
    required this.onToggle,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          Checkbox(
            value: item.isChecked,
            onChanged: (_) => onToggle(),
            activeColor: const Color(0xFFF59E0B),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          Expanded(
            child: Text(
              item.text,
              style: TextStyle(
                fontSize: 16,
                color: item.isChecked ? AppTheme.getTextSecondaryColor(context) : AppTheme.getTextPrimaryColor(context),
                decoration: item.isChecked ? TextDecoration.lineThrough : null,
              ),
            ),
          ),
          IconButton(
            onPressed: onDelete,
            icon: Icon(Icons.close, size: 20, color: AppTheme.getIconColor(context)),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }
}

class _FolderOption extends StatelessWidget {
  final String name;
  final IconData icon;
  final Color color;
  final bool isSelected;
  final VoidCallback onTap;

  const _FolderOption({
    required this.name,
    required this.icon,
    required this.color,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        margin: const EdgeInsets.only(right: 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? color.withOpacity(0.15) : AppTheme.getSurfaceColor(context),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? color : AppTheme.getDividerColor(context),
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: isSelected ? color : AppTheme.getIconColor(context)),
            const SizedBox(width: 6),
            Text(
              name,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                color: isSelected ? color : AppTheme.getTextSecondaryColor(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Function to show the checklist modal
void showChecklistModal(BuildContext context, {Note? note}) {
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (context) => ChecklistModal(note: note),
  );
}

/// Shows the sync status of the note being edited. Hidden until the note has
/// been saved, because before that there is nothing to sync.
class _SyncRow extends StatelessWidget {
  final String? Function() noteId;
  const _SyncRow({required this.noteId});

  @override
  Widget build(BuildContext context) {
    context.watch<NotesProvider>(); // so the row appears once the note is saved
    final id = noteId();
    if (id == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 20, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SyncStatusChip(
          noteId: id,
          onTap: () {
            final status = context.read<NotesProvider>().syncStatusOf(id);
            if (status == SyncStatus.conflict) {
              Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => ConflictScreen(noteId: id)));
            }
          },
        ),
      ),
    );
  }
}
