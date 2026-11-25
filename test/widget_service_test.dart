import 'package:flutter_test/flutter_test.dart';
import 'package:smartnotes_app/providers/notes_provider.dart';
import 'package:smartnotes_app/services/widget_service.dart';

void main() {
  late WidgetService service;
  late NotesProvider provider;
  late List<String> written;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    service = WidgetService.instance;
    provider = NotesProvider();
    written = [];
    service.writer = (json) async => written.add(json);
    service.debounce = Duration.zero;
    service.attach(provider);
  });

  test('does not blank the widget while notes are still loading', () async {
    service.isSignedIn = (_) => true;
    expect(provider.isLoading, isTrue);
    await service.syncNow();
    expect(written, isEmpty);
  });

  test('signed out writes a signed-out snapshot, and only once', () async {
    service.isSignedIn = (_) => false;
    await service.syncNow();
    await service.syncNow();
    expect(written, hasLength(1));
    expect(written.single.contains('"signedIn":false'), isTrue);
    expect(written.single.contains('"notes":[]'), isTrue);
  });
}
