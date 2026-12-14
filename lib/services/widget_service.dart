import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
import '../providers/notes_provider.dart';
import 'app_lock.dart';
import 'widget_link_router.dart';
import 'widget_snapshot.dart';

const kWidgetAppGroupId = 'group.com.shradharathod.smartnotes';
const kWidgetDataKey = 'widget_snapshot';
const kAndroidWidgetProviders = [
  'com.smartnotesai.app.widget.SmallWidgetProvider',
  'com.smartnotesai.app.widget.MediumWidgetProvider',
];
const kIosWidgetKind = 'SmartNoteWidget';

/// Keeps the home-screen widgets in step with NotesProvider (the single source
/// of truth) and receives widget taps.
class WidgetService {
  WidgetService._();

  static final WidgetService instance = WidgetService._();

  final WidgetLinkRouter linkRouter = WidgetLinkRouter();

  /// Seams for tests.
  @visibleForTesting
  Future<void> Function(String json) writer = _writeToPlatform;
  @visibleForTesting
  bool Function(NotesProvider provider) isSignedIn = _defaultIsSignedIn;
  @visibleForTesting
  Duration debounce = const Duration(milliseconds: 500);

  NotesProvider? _provider;
  Timer? _timer;
  String? _lastWritten;

  bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Call once, before runApp, so a tap that cold-starts the app is captured.
  Future<void> initialize() async {
    if (!_supported) return;
    try {
      await HomeWidget.setAppGroupId(kWidgetAppGroupId);
      final launchUri = await HomeWidget.initiallyLaunchedFromHomeWidget();
      linkRouter.submitUri(launchUri);
      HomeWidget.widgetClicked.listen(linkRouter.submitUri);
    } catch (e) {
      debugPrint('WidgetService: could not start widget link handling: $e');
    }
  }

  /// Starts mirroring [provider] to the widgets.
  void attach(NotesProvider provider) {
    _provider?.removeListener(_schedule);
    _provider = provider;
    provider.addListener(_schedule);
    AppLock.instance
      ..removeListener(_schedule)
      ..addListener(_schedule);
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(debounce, syncNow);
  }

  @visibleForTesting
  Future<void> syncNow() async {
    final provider = _provider;
    if (provider == null) return;

    final signedIn = isSignedIn(provider);
    // While notes are still loading the list is empty; don't blank the widget.
    if (signedIn && provider.isLoading) return;

    final json = buildWidgetSnapshot(
      provider.notes,
      signedIn: signedIn,
      // With App Lock on, the home screen shows no note titles either.
      hideTitles: AppLock.instance.enabled,
    ).toJsonString();
    if (json == _lastWritten) return;

    try {
      await writer(json);
      _lastWritten = json;
    } catch (e) {
      debugPrint('WidgetService: could not update widgets: $e');
    }
  }

  static bool _defaultIsSignedIn(NotesProvider provider) =>
      provider.isGuestMode || FirebaseAuth.instance.currentUser != null;

  static Future<void> _writeToPlatform(String json) async {
    if (!WidgetService.instance._supported) return;
    await HomeWidget.saveWidgetData<String>(kWidgetDataKey, json);
    if (defaultTargetPlatform == TargetPlatform.android) {
      for (final name in kAndroidWidgetProviders) {
        await HomeWidget.updateWidget(qualifiedAndroidName: name);
      }
    } else {
      await HomeWidget.updateWidget(iOSName: kIosWidgetKind);
    }
  }
}
