import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../models/note.dart';
import '../models/note_conflict.dart';
import '../providers/notes_provider.dart';
import '../theme/app_theme.dart';
import '../utils/conflict_merge.dart';
import '../utils/device_identity.dart';
import '../widgets/animated_notification.dart';

/// Lets the person choose between two versions of a note that were changed on
/// two devices at the same time. Both stay recoverable in Version History.
class ConflictScreen extends StatefulWidget {
  final String noteId;
  const ConflictScreen({super.key, required this.noteId});

  @override
  State<ConflictScreen> createState() => _ConflictScreenState();
}

class _ConflictScreenState extends State<ConflictScreen> {
  bool _merging = false;
  bool _saving = false;
  final _titleController = TextEditingController();
  final _contentController = TextEditingController();
  List<ChecklistItem>? _mergedItems;

  @override
  void dispose() {
    _titleController.dispose();
    _contentController.dispose();
    super.dispose();
  }

  Note? _noteIn(NotesProvider p) => [...p.notes, ...p.trash]
      .where((n) => n.id == widget.noteId)
      .firstOrNull;

  void _startMerge(NoteConflict conflict) {
    final draft = buildMergeDraft(conflict.remote, conflict.local);
    _titleController.text = draft.title;
    _contentController.text = draft.content;
    _mergedItems = draft.checklistItems;
    setState(() => _merging = true);
  }

  Future<void> _resolve(
    NoteConflict conflict,
    List<NoteConflict> all,
    ConflictResolution resolution,
  ) async {
    final provider = context.read<NotesProvider>();
    final note = _noteIn(provider);
    if (note == null || _saving) return;
    setState(() => _saving = true);
    await provider.resolveConflict(
      current: note,
      conflict: conflict,
      resolution: resolution,
      mergedTitle: _titleController.text,
      mergedContent: _contentController.text,
      mergedChecklist: _mergedItems,
      othersOpen: all.length - 1,
    );
    if (!mounted) return;
    AnimatedNotification.show(
      context,
      type: NotificationType.success,
      customMessage: AppLocalizations.of(context).conflictResolved,
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final provider = context.read<NotesProvider>();
    return Scaffold(
      backgroundColor: AppTheme.getBackgroundColor(context),
      appBar: AppBar(
        title: Text(l10n.conflictTitle),
        backgroundColor: AppTheme.getBackgroundColor(context),
        elevation: 0,
      ),
      body: StreamBuilder<List<NoteConflict>>(
        stream: provider.watchOpenConflicts(widget.noteId),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final conflicts = snapshot.data!;
          if (conflicts.isEmpty) {
            return Center(child: Text(l10n.conflictNone));
          }
          final conflict = conflicts.first;
          return _merging
              ? _mergeView(context, conflict, conflicts)
              : _chooseView(context, conflict, conflicts);
        },
      ),
    );
  }

  Widget _chooseView(
      BuildContext context, NoteConflict conflict, List<NoteConflict> all) {
    final l10n = AppLocalizations.of(context);
    final mine = DeviceIdentity.idOrEmpty;
    // The side saved by this phone is "this device", the other one is not.
    String whose(ConflictSide side) {
      final name = side.deviceName.isEmpty ? '' : ' (${side.deviceName})';
      return side.deviceId.isNotEmpty && side.deviceId == mine
          ? '${l10n.conflictThisDevice}$name'
          : '${l10n.conflictOtherDevice}$name';
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(l10n.conflictIntro,
            style: TextStyle(color: AppTheme.getTextSecondaryColor(context))),
        const SizedBox(height: 16),
        _SideCard(
            heading: whose(conflict.remote), side: conflict.remote),
        const SizedBox(height: 12),
        _SideCard(
            heading: whose(conflict.local), side: conflict.local),
        const SizedBox(height: 20),
        // "Mine" is whichever side this phone made. If neither is (another
        // device made both), the late edit counts as the one in hand.
        Builder(builder: (context) {
          final mineIsCurrent = conflict.remote.deviceId == mine &&
              conflict.local.deviceId != mine;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ElevatedButton(
                onPressed: _saving
                    ? null
                    : () => _resolve(
                        conflict,
                        all,
                        mineIsCurrent
                            ? ConflictResolution.keepCurrent
                            : ConflictResolution.keepIncoming),
                child: Text(l10n.conflictKeepMine),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _saving
                    ? null
                    : () => _resolve(
                        conflict,
                        all,
                        mineIsCurrent
                            ? ConflictResolution.keepIncoming
                            : ConflictResolution.keepCurrent),
                child: Text(l10n.conflictKeepOther),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _saving ? null : () => _startMerge(conflict),
                child: Text(l10n.conflictMerge),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l10n.conflictReviewLater),
              ),
            ],
          );
        }),
      ],
    );
  }

  Widget _mergeView(
      BuildContext context, NoteConflict conflict, List<NoteConflict> all) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(l10n.conflictMergeHint,
            style: TextStyle(color: AppTheme.getTextSecondaryColor(context))),
        const SizedBox(height: 12),
        TextField(
          controller: _titleController,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        if (_mergedItems != null && _mergedItems!.isNotEmpty)
          ..._mergedItems!.map((item) => CheckboxListTile(
                value: item.isChecked,
                title: Text(item.text),
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: (v) => setState(() {
                  final i = _mergedItems!.indexOf(item);
                  _mergedItems![i] = ChecklistItem(
                      id: item.id, text: item.text, isChecked: v ?? false);
                }),
              ))
        else
          TextField(
            controller: _contentController,
            maxLines: null,
            minLines: 8,
            decoration: const InputDecoration(border: OutlineInputBorder()),
          ),
        const SizedBox(height: 16),
        ElevatedButton(
          onPressed: _saving
              ? null
              : () => _resolve(conflict, all, ConflictResolution.merged),
          child: Text(l10n.conflictSaveMerged),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => setState(() => _merging = false),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}

class _SideCard extends StatelessWidget {
  final String heading;
  final ConflictSide side;
  const _SideCard({required this.heading, required this.side});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final secondary = AppTheme.getTextSecondaryColor(context);
    final text = side.previewText.trim();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.getCardColor(context),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(heading,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          if (side.updatedAt != null)
            Text(
              l10n.conflictEdited(
                  DateFormat.yMMMd().add_jm().format(side.updatedAt!)),
              style: TextStyle(fontSize: 12, color: secondary),
            ),
          const SizedBox(height: 8),
          if (side.isDeleted)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Icon(Icons.delete_outline, size: 16, color: Colors.red.shade400),
                  const SizedBox(width: 4),
                  Text(l10n.conflictDeletedNote,
                      style: TextStyle(color: Colors.red.shade400)),
                ],
              ),
            ),
          Text(side.title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          if (text.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(text, maxLines: 6, overflow: TextOverflow.ellipsis),
          ],
        ],
      ),
    );
  }
}
