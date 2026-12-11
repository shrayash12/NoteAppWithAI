import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/note.dart';
import '../utils/note_autosaver.dart';
import '../utils/edit_history.dart';
import '../utils/version_recorder.dart';
import '../models/note_version.dart';
import 'version_history_screen.dart';
import 'conflict_screen.dart';
import '../widgets/sync_status_chip.dart';
import '../models/sync_status.dart';
import '../providers/notes_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/animated_notification.dart';
import '../widgets/ai_disclosure_dialog.dart';
import '../services/ai_service.dart';
import '../l10n/app_localizations.dart';

class TextNoteModal extends StatefulWidget {
  final Note? note;

  const TextNoteModal({super.key, this.note});

  @override
  State<TextNoteModal> createState() => _TextNoteModalState();
}

/// Everything in this editor that undo and redo can bring back.
class _TextEditState {
  final TextEditingValue title;
  final TextEditingValue content;
  final List<String> tags;
  final String? folderId;
  const _TextEditState(this.title, this.content, this.tags, this.folderId);

  /// Cursor positions don't count: moving the cursor is not an edit.
  static bool same(_TextEditState a, _TextEditState b) =>
      a.title.text == b.title.text &&
      a.content.text == b.content.text &&
      a.folderId == b.folderId &&
      a.tags.length == b.tags.length &&
      Iterable<int>.generate(a.tags.length).every((i) => a.tags[i] == b.tags[i]);
}

class _TextNoteModalState extends State<TextNoteModal> {
  late TextEditingController _titleController;
  late TextEditingController _contentController;
  late TextEditingController _tagController;

  bool _isFavorite = false;
  bool _isLocked = false;
  List<String> _tags = [];
  late final NoteAutosaver _autosave;
  late final AppLifecycleListener _lifecycle;
  late final EditHistory<_TextEditState> _history;
  late final VersionRecorder _versions;
  final ValueNotifier<int> _historyChanged = ValueNotifier(0);
  bool _applying = false; // true while undo/redo/restore changes the fields
  String _untitled = '';
  String? _selectedFolderId;
  DateTime? _reminderDateTime;
  bool _aiEnhanceLoading = false;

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
    _contentController = TextEditingController(text: widget.note?.content ?? '');
    _tagController = TextEditingController();

    if (widget.note != null) {
      _isFavorite = widget.note!.isFavorite;
      _isLocked = widget.note!.isLocked;
      _tags = List.from(widget.note!.tags);
      _selectedFolderId = widget.note!.folderId;
      _reminderDateTime = widget.note!.reminderDateTime;
    }
    _history = EditHistory<_TextEditState>(_snapshot(), same: _TextEditState.same);
    _titleController.addListener(_autosave.schedule);
    _contentController.addListener(_autosave.schedule);
    _titleController.addListener(_recordEdit);
    _contentController.addListener(_recordEdit);
  }

  _TextEditState _snapshot() => _TextEditState(
        _titleController.value,
        _contentController.value,
        List.of(_tags),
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
    } else if (before.content.text != after.content.text) {
      final kind = classifyTextEdit(before.content.text, after.content.text);
      group = kind.group == null ? null : 'content:${kind.group}';
      endGroup = kind.endGroup;
    }
    final couldUndo = _history.canUndo, couldRedo = _history.canRedo;
    _history.record(after, group: group, endGroup: endGroup);
    if (!_TextEditState.same(before, after)) {
      _versions.noteChanged(_currentForVersion);
    }
    if (couldUndo != _history.canUndo || couldRedo != _history.canRedo) {
      _historyChanged.value++;
    }
  }

  /// Shows [state] in the editor without that counting as a new edit.
  void _show(_TextEditState from, _TextEditState state) {
    _applying = true;
    try {
      _titleController.value = state.title.copyWith(
        selection: TextSelection.collapsed(
            offset: cursorAfterChange(from.title.text, state.title.text)),
        composing: TextRange.empty,
      );
      _contentController.value = state.content.copyWith(
        selection: TextSelection.collapsed(
            offset: cursorAfterChange(from.content.text, state.content.text)),
        composing: TextRange.empty,
      );
      _tags = List.of(state.tags);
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _untitled = AppLocalizations.of(context).untitledNote;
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
    _contentController.dispose();
    _tagController.dispose();
    super.dispose();
  }



  void _addTag() {
    final tag = _tagController.text.trim();
    if (tag.isNotEmpty && !_tags.contains(tag)) {
      setState(() {
        _tags.add(tag);
        _tagController.clear();
      });
    }
  }

  void _removeTag(String tag) {
    setState(() {
      _tags.remove(tag);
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

  /// The note as shown now, or null while a new note is still empty.
  Note? _draft(Note? saved) {
    final title = _titleController.text;
    final content = _contentController.text;
    if (widget.note == null && title.isEmpty && content.isEmpty) return null;
    final now = DateTime.now();
    final base = saved ??
        context.read<NotesProvider>().createNote(
              title: _untitled,
              content: '',
              type: NoteType.text,
            );
    return base.copyWith(
      title: title.isEmpty ? _untitled : title,
      content: content,
      updatedAt: now,
      isFavorite: _isFavorite,
      isLocked: _isLocked,
      tags: List.of(_tags),
      folderId: _selectedFolderId,
      clearFolder: _selectedFolderId == null,
      reminderDateTime: _reminderDateTime,
      clearReminder: _reminderDateTime == null,
    );
  }

  /// The note as it is on screen, ready to be saved as a version. Null while
  /// a new note is still empty.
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
    // Show the restored text. It becomes an undoable step, so Undo goes back
    // to what was there before.
    final from = _history.current;
    _applying = true;
    _titleController.text = restored.title == _untitled ? '' : restored.title;
    _contentController.text = restored.content;
    _tags = List.of(restored.tags);
    _applying = false;
    _history.record(_snapshot());
    _historyChanged.value++;
    setState(() {});
    _autosave.flush();
    // Keep the cursor where the text changed.
    _contentController.selection = TextSelection.collapsed(
        offset: cursorAfterChange(from.content.text, _contentController.text));
  }

  /// Runs as the editor closes, however it was closed.
  void _finish() {
    // A tag typed but not yet added still counts.
    final tag = _tagController.text.trim();
    if (tag.isNotEmpty && !_tags.contains(tag)) _tags.add(tag);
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

  Future<void> _aiEnhance() async {
    final l10n = AppLocalizations.of(context);
    if (_contentController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.aiErrorEmptyInput)),
      );
      return;
    }

    final allowed = await ensureAiDisclosureAccepted(context);
    if (!allowed) return;
    if (!mounted) return;

    setState(() => _aiEnhanceLoading = true);
    try {
      final enhanced = await AIService.enhanceWriting(_contentController.text);
      if (!mounted) return;
      setState(() => _aiEnhanceLoading = false);
      _showEnhancedPreview(enhanced);
    } on AIServiceException catch (e) {
      if (!mounted) return;
      setState(() => _aiEnhanceLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      if (!mounted) return;
      setState(() => _aiEnhanceLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.aiErrorGeneric)));
    }
  }

  void _showEnhancedPreview(String enhanced) {
    final l10n = AppLocalizations.of(context);
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.aiResult),
        content: SingleChildScrollView(child: Text(enhanced)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.aiDiscard),
          ),
          TextButton(
            onPressed: () {
              setState(() => _contentController.text = enhanced);
              Navigator.pop(dialogContext);
            },
            child: Text(l10n.aiApply),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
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
                  // Favorite button
                  IconButton(
                    onPressed: () {
                      setState(() {
                        _isFavorite = !_isFavorite;
                      });
                    },
                    icon: Icon(
                      _isFavorite ? Icons.star : Icons.star_outline,
                      color: _isFavorite ? Colors.amber : AppTheme.getIconColor(context),
                    ),
                  ),
                  // Lock button
                  IconButton(
                    onPressed: () {
                      setState(() {
                        _isLocked = !_isLocked;
                      });
                    },
                    icon: Icon(
                      _isLocked ? Icons.lock : Icons.lock_outline,
                      color: _isLocked ? AppTheme.primaryPurple : AppTheme.getIconColor(context),
                    ),
                  ),
                  // Undo / redo
                  ValueListenableBuilder<int>(
                    valueListenable: _historyChanged,
                    builder: (context, _, __) => Row(
                      mainAxisSize: MainAxisSize.min,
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
                      ],
                    ),
                  ),
                  const Spacer(),
                  PopupMenuButton<String>(
                    tooltip: l10n.moreOptions,
                    icon: Icon(Icons.more_vert, color: AppTheme.getIconColor(context)),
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
                  // Close button
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, color: AppTheme.getIconColor(context)),
                  ),
                ],
              ),
            ),

            // Where this note is on its way to the cloud
            _SyncRow(noteId: () => _autosave.saved?.id ?? widget.note?.id),

            // Note content area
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
                        hintText: l10n.noteTitleHint,
                        hintStyle: TextStyle(
                          color: AppTheme.getTextSecondaryColor(context),
                          fontWeight: FontWeight.w600,
                        ),
                        border: InputBorder.none,
                      ),
                    ),

                    // Content area with colored background
                    Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(minHeight: 200),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: AppTheme.getSurfaceColor(context),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: TextField(
                        controller: _contentController,
                        maxLines: null,
                        style: TextStyle(
                          fontSize: 16,
                          color: AppTheme.getTextPrimaryColor(context),
                          height: 1.5,
                        ),
                        decoration: InputDecoration(
                          hintText: l10n.startTypingHint,
                          hintStyle: TextStyle(
                            color: AppTheme.getTextSecondaryColor(context),
                          ),
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                    ),

                    const SizedBox(height: 16),

                    // AI Enhance button
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _aiEnhanceLoading ? null : _aiEnhance,
                        icon: _aiEnhanceLoading
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.auto_awesome, size: 18),
                        label: Text(l10n.aiEnhance),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.getIconColor(context),
                          side: BorderSide(color: AppTheme.getDividerColor(context)),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(height: 20),

                    // Folder section
                    Row(
                      children: [
                        Icon(Icons.folder_outlined,
                            size: 20, color: AppTheme.getIconColor(context)),
                        const SizedBox(width: 8),
                        Text(
                          l10n.folderLabel,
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
                          // No folder option
                          _FolderOption(
                            name: l10n.none,
                            icon: Icons.folder_off_outlined,
                            color: Colors.grey,
                            isSelected: _selectedFolderId == null,
                            onTap: () {
                              setState(() {
                                _selectedFolderId = null;
                              });
                            },
                          ),
                          // Assignable folders
                          ..._assignableFolders.map((folder) {
                            return _FolderOption(
                              name: folder.name,
                              icon: folder.icon,
                              color: folder.color,
                              isSelected: _selectedFolderId == folder.id,
                              onTap: () {
                                setState(() {
                                  _selectedFolderId = folder.id;
                                });
                              },
                            );
                          }),
                        ],
                      ),
                    ),

                    const SizedBox(height: 20),

                    // Tags section
                    Row(
                      children: [
                        Icon(Icons.label_outline,
                            size: 20, color: AppTheme.getIconColor(context)),
                        const SizedBox(width: 8),
                        Text(
                          'Tags',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.getIconColor(context),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Tag chips
                    if (_tags.isNotEmpty)
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _tags.map((tag) {
                          return Chip(
                            label: Text(tag),
                            deleteIcon: const Icon(Icons.close, size: 16),
                            onDeleted: () => _removeTag(tag),
                            backgroundColor: AppTheme.primaryPurple.withOpacity(0.1),
                            labelStyle: const TextStyle(
                              color: AppTheme.primaryPurple,
                              fontSize: 12,
                            ),
                            deleteIconColor: AppTheme.primaryPurple,
                            side: BorderSide.none,
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                          );
                        }).toList(),
                      ),

                    if (_tags.isNotEmpty) const SizedBox(height: 8),

                    // Add tag input
                    Row(
                      children: [
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: AppTheme.getSurfaceColor(context),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: TextField(
                              controller: _tagController,
                              style: const TextStyle(fontSize: 14),
                              decoration: InputDecoration(
                                hintText: 'Add tag...',
                                hintStyle: TextStyle(color: AppTheme.getTextSecondaryColor(context)),
                                border: InputBorder.none,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              onSubmitted: (_) => _addTag(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: _addTag,
                          child: const Text(
                            'Add',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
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
                          label: Text(l10n.addReminder),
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

            // Changes are saved as you type, so there is nothing to confirm.
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  gradient: AppTheme.fabGradient,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: ElevatedButton.icon(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.check, size: 18),
                  label: Text(l10n.done),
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
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: color.withOpacity(0.2),
                    blurRadius: 4,
                    spreadRadius: 1,
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 18,
              color: isSelected ? color : AppTheme.getIconColor(context),
            ),
            const SizedBox(width: 6),
            Text(
              name,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                color: isSelected ? color : AppTheme.getIconColor(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Function to show the text note modal
void showTextNoteModal(BuildContext context, {Note? note}) {
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (context) => TextNoteModal(note: note),
  );
}

// Keep the old TextNoteScreen for backwards compatibility but redirect to modal
class TextNoteScreen extends StatelessWidget {
  final Note? note;

  const TextNoteScreen({super.key, this.note});

  @override
  Widget build(BuildContext context) {
    // Show the modal and pop this screen
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Navigator.pop(context);
      showTextNoteModal(context, note: note);
    });

    return const Scaffold(
      body: Center(
        child: CircularProgressIndicator(),
      ),
    );
  }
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
