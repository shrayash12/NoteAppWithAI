import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/note.dart';
import '../providers/notes_provider.dart';
import '../screens/checklist_screen.dart';
import '../screens/text_note_screen.dart';
import '../widgets/document_note_modal.dart';
import '../widgets/drawing_preview_dialog.dart';
import '../widgets/lock_bottom_sheet.dart';
import '../widgets/photo_preview_modal.dart';
import '../widgets/voice_note_preview_sheet.dart';

/// Opens [note] in the right viewer, asking for the app-lock PIN or biometric
/// first when the note is locked and app lock is on (same rule as the lists).
Future<void> openNoteWithLockCheck(BuildContext context, Note note) async {
  if (note.isLocked) {
    final provider = context.read<NotesProvider>();
    if (provider.appLockEnabled) {
      final unlocked = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) =>
            LockBottomSheet(biometricEnabled: provider.biometricEnabled),
      );
      if (unlocked != true) return;
    }
  }
  if (!context.mounted) return;

  switch (note.type) {
    case NoteType.drawing:
      showDrawingPreview(context, note);
    case NoteType.photo:
      showPhotoPreviewModal(context, note);
    case NoteType.checklist:
      showChecklistModal(context, note: note);
    case NoteType.document:
      showDocumentNoteModal(context, note);
    case NoteType.voice:
      showVoiceNotePreview(context, note);
    case NoteType.text:
      showTextNoteModal(context, note: note);
  }
}
