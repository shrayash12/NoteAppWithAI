import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/services/widget_link_router.dart';

void main() {
  late DateTime clock;
  late WidgetLinkRouter router;
  late List<WidgetAction> got;

  void handler(WidgetAction a) => got.add(a);

  setUp(() {
    clock = DateTime(2026, 1, 1, 12);
    router = WidgetLinkRouter(now: () => clock);
    got = [];
  });

  test('parses new-note and note links', () {
    expect(WidgetLinkRouter.parse(Uri.parse('smartnotes://new-note')),
        isA<NewNoteAction>());
    final open = WidgetLinkRouter.parse(Uri.parse('smartnotes://note/abc-123'));
    expect(open, isA<OpenNoteAction>());
    expect((open as OpenNoteAction).noteId, 'abc-123');
  });

  test('rejects unknown, malformed or foreign links', () {
    for (final u in [
      'smartnotes://note',
      'smartnotes://note/a/b',
      'smartnotes://delete/abc',
      'smartnotes://open',
      'https://example.com/note/abc',
    ]) {
      expect(WidgetLinkRouter.parse(Uri.parse(u)), isNull, reason: u);
    }
    expect(WidgetLinkRouter.parse(null), isNull);
  });

  test('warm start: runs immediately when attached', () {
    router.attach(handler);
    expect(router.submitUri(Uri.parse('smartnotes://note/n1')), isTrue);
    expect((got.single as OpenNoteAction).noteId, 'n1');
  });

  test('cold start: waits for the main screen, then runs once', () {
    router.submitUri(Uri.parse('smartnotes://note/n1'));
    expect(got, isEmpty);
    expect(router.hasPending, isTrue);
    router.attach(handler);
    expect(got, hasLength(1));
    router.detach(handler);
    router.attach(handler);
    expect(got, hasLength(1));
  });

  test('the same link twice in quick succession opens once', () {
    router.attach(handler);
    router.submitUri(Uri.parse('smartnotes://note/n1'));
    clock = clock.add(const Duration(milliseconds: 200));
    router.submitUri(Uri.parse('smartnotes://note/n1'));
    expect(got, hasLength(1));
  });

  test('different notes in quick succession both open', () {
    router.attach(handler);
    router.submitUri(Uri.parse('smartnotes://note/n1'));
    router.submitUri(Uri.parse('smartnotes://note/n2'));
    expect(got, hasLength(2));
  });

  test('a stale pending link is dropped', () {
    router.submitUri(Uri.parse('smartnotes://new-note'));
    clock = clock.add(WidgetLinkRouter.pendingTtl + const Duration(seconds: 1));
    router.attach(handler);
    expect(got, isEmpty);
  });
}
