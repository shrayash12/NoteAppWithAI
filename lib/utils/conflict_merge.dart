import '../models/note.dart';
import '../models/note_conflict.dart';

/// A proposed combined note for the person to read and edit. Nothing is
/// merged silently: this is only the starting text of the merge screen.
class MergeDraft {
  final String title;
  final String content;
  final List<ChecklistItem>? checklistItems;
  const MergeDraft(this.title, this.content, this.checklistItems);
}

MergeDraft buildMergeDraft(ConflictSide current, ConflictSide incoming) {
  final title = incoming.title.isNotEmpty ? incoming.title : current.title;

  String content;
  if (current.content == incoming.content) {
    content = current.content;
  } else if (incoming.content.isEmpty) {
    content = current.content;
  } else if (current.content.isEmpty) {
    content = incoming.content;
  } else if (current.content.contains(incoming.content)) {
    content = current.content;
  } else if (incoming.content.contains(current.content)) {
    content = incoming.content;
  } else {
    content = '${current.content}\n\n${incoming.content}';
  }

  List<ChecklistItem>? items;
  if (current.checklistItems != null || incoming.checklistItems != null) {
    final byId = <String, ChecklistItem>{};
    for (final item in [
      ...?current.checklistItems,
      ...?incoming.checklistItems,
    ]) {
      final existing = byId[item.id];
      byId[item.id] = existing == null
          ? item
          : ChecklistItem(
              id: item.id,
              text: item.text,
              // Ticked on either device counts as ticked.
              isChecked: existing.isChecked || item.isChecked,
            );
    }
    items = byId.values.toList();
  }
  return MergeDraft(title, content, items);
}
