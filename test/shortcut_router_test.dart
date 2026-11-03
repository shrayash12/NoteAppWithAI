import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/services/shortcut_service.dart';

void main() {
  late DateTime clock;
  late ShortcutRouter router;
  late List<String> opened;

  void handler(String id) => opened.add(id);

  setUp(() {
    clock = DateTime(2026, 1, 1, 12);
    router = ShortcutRouter(now: () => clock);
    opened = [];
  });

  test('warm start: runs immediately when a handler is attached', () {
    router.attach(handler);
    expect(router.submit(ShortcutRouter.newNote), isTrue);
    expect(opened, [ShortcutRouter.newNote]);
  });

  test('cold start: waits for a handler, then runs exactly once', () {
    expect(router.submit(ShortcutRouter.voiceNote), isTrue);
    expect(opened, isEmpty);
    expect(router.hasPending, isTrue);

    router.attach(handler);
    expect(opened, [ShortcutRouter.voiceNote]);
    expect(router.hasPending, isFalse);

    router.detach(handler);
    router.attach(handler);
    expect(opened, [ShortcutRouter.voiceNote]);
  });

  test('only the most recent pending shortcut runs', () {
    router.submit(ShortcutRouter.newNote);
    router.submit(ShortcutRouter.aiAssistant);
    router.attach(handler);
    expect(opened, [ShortcutRouter.aiAssistant]);
  });

  test('ignores unknown and null identifiers', () {
    router.attach(handler);
    expect(router.submit('delete_everything'), isFalse);
    expect(router.submit(null), isFalse);
    expect(opened, isEmpty);
  });

  test('rapid repeat taps of the same shortcut open it once', () {
    router.attach(handler);
    router.submit(ShortcutRouter.scanDocument);
    clock = clock.add(const Duration(milliseconds: 300));
    router.submit(ShortcutRouter.scanDocument);
    expect(opened, [ShortcutRouter.scanDocument]);
  });

  test('same shortcut again after the duplicate window opens again', () {
    router.attach(handler);
    router.submit(ShortcutRouter.scanDocument);
    clock = clock
        .add(ShortcutRouter.duplicateWindow + const Duration(milliseconds: 1));
    router.submit(ShortcutRouter.scanDocument);
    expect(opened, [ShortcutRouter.scanDocument, ShortcutRouter.scanDocument]);
  });

  test('different shortcuts in quick succession both run', () {
    router.attach(handler);
    router.submit(ShortcutRouter.newNote);
    router.submit(ShortcutRouter.voiceNote);
    expect(opened, [ShortcutRouter.newNote, ShortcutRouter.voiceNote]);
  });

  test('a stale pending shortcut is dropped', () {
    router.submit(ShortcutRouter.newNote);
    clock = clock.add(ShortcutRouter.pendingTtl + const Duration(seconds: 1));
    router.attach(handler);
    expect(opened, isEmpty);
  });

  test('a detached handler is not called', () {
    router.attach(handler);
    router.detach(handler);
    router.submit(ShortcutRouter.newNote);
    expect(opened, isEmpty);
    expect(router.hasPending, isTrue);
  });
}
