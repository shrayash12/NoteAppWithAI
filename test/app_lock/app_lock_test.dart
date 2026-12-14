import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartnotes_app/l10n/app_localizations.dart';
import 'package:smartnotes_app/services/app_lock.dart';
import 'package:smartnotes_app/services/widget_snapshot.dart';
import 'package:smartnotes_app/utils/app_lock_service.dart';
import 'package:smartnotes_app/widgets/app_lock_gate.dart';
import 'package:smartnotes_app/models/note.dart';

class FakeActions extends AppLockActions {
  bool biometricOk = false;
  bool signedIn = true;
  int prompts = 0;
  int signOuts = 0;
  int resets = 0;

  @override
  Future<bool> biometricEnabled() async => true;
  @override
  Future<bool> biometric(String reason) async {
    prompts++;
    return biometricOk;
  }

  @override
  Future<bool> deviceAuth(String reason) async => true;
  @override
  bool canSignOut(BuildContext context) => signedIn;
  @override
  Future<void> signOut(BuildContext context) async => signOuts++;
  @override
  Future<void> resetLocks(BuildContext context, AppLock lock) async {
    resets++;
    await lock.setEnabled(false);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late AppLock lock;

  setUp(() {
    now = DateTime(2026, 12, 14, 12);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    lock = AppLock(now: () => now);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('smartnotes/privacy'), (call) async => null);
  });

  void background(Duration away) {
    lock.didChangeAppLifecycleState(AppLifecycleState.inactive);
    lock.didChangeAppLifecycleState(AppLifecycleState.hidden);
    lock.didChangeAppLifecycleState(AppLifecycleState.paused);
    now = now.add(away);
    lock.didChangeAppLifecycleState(AppLifecycleState.hidden);
    lock.didChangeAppLifecycleState(AppLifecycleState.inactive);
    lock.didChangeAppLifecycleState(AppLifecycleState.resumed);
  }

  group('when it locks', () {
    test('off by default', () async {
      await lock.load();
      background(const Duration(days: 1));
      expect(lock.locked, isFalse);
      expect(lock.obscured, isFalse);
    });

    test('locks at start when turned on, and remembers the delay', () async {
      await lock.load();
      await lock.setEnabled(true);
      await lock.setDelay(const Duration(minutes: 5));
      final next = AppLock(now: () => now);
      await next.load();
      expect(next.locked, isTrue);
      expect(next.delay, const Duration(minutes: 5));
    });

    test('locks only after being away long enough', () async {
      await lock.setEnabled(true);
      background(const Duration(seconds: 59));
      expect(lock.locked, isFalse);
      background(const Duration(minutes: 1));
      expect(lock.locked, isTrue);
    });

    test('immediately means on leaving', () async {
      await lock.setEnabled(true);
      await lock.setDelay(Duration.zero);
      lock.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(lock.locked, isTrue);
    });

    test('a clock moved back locks', () async {
      await lock.setEnabled(true);
      background(const Duration(hours: -2));
      expect(lock.locked, isTrue);
    });

    test('a system prompt (inactive only) never locks', () async {
      await lock.setEnabled(true);
      await lock.setDelay(Duration.zero);
      lock.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(lock.obscured, isTrue);
      lock.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(lock.locked, isFalse);
      expect(lock.obscured, isFalse);
    });

    test('unlocking is not undone by the way back from a passcode screen', () async {
      await lock.setEnabled(true);
      await lock.setDelay(Duration.zero);
      lock.didChangeAppLifecycleState(AppLifecycleState.paused);
      lock.unlock();
      lock.didChangeAppLifecycleState(AppLifecycleState.hidden);
      lock.didChangeAppLifecycleState(AppLifecycleState.inactive);
      lock.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(lock.locked, isFalse);
    });

    test('the biometric prompt is offered once per time the app is opened', () async {
      await lock.setEnabled(true);
      background(const Duration(minutes: 2));
      expect(lock.takeBiometricPrompt(), isTrue);
      expect(lock.takeBiometricPrompt(), isFalse);
      background(const Duration(seconds: 1));
      expect(lock.takeBiometricPrompt(), isTrue);
    });
  });

  group('PIN attempts', () {
    test('wrong PINs are slowed down, and the right one resets the count', () async {
      await AppLockService.savePin('1234');
      for (var i = 0; i < 4; i++) {
        expect((await AppLockService.tryPin('0000', now: now)).wait, Duration.zero);
      }
      expect((await AppLockService.tryPin('0000', now: now)).wait, const Duration(seconds: 30));
      // Even the right PIN waits.
      expect((await AppLockService.tryPin('1234', now: now)).ok, isFalse);
      now = now.add(const Duration(seconds: 31));
      expect((await AppLockService.tryPin('1234', now: now)).ok, isTrue);
      expect((await AppLockService.tryPin('0000', now: now)).wait, Duration.zero);
      expect(AppLockService.waitAfter(50), const Duration(minutes: 5));
    });
  });

  test('home-screen widgets show no titles while App Lock is on', () {
    final note = Note(
        id: 'a', title: 'Secret', content: '', type: NoteType.text,
        createdAt: now, updatedAt: now);
    final s = buildWidgetSnapshot([note], signedIn: true, hideTitles: true);
    expect(s.toJsonString(), isNot(contains('Secret')));
    expect(s.notes.single.locked, isTrue);
  });

  group('lock screen', () {
    final actions = FakeActions();

    Future<void> pumpApp(WidgetTester tester) async {
      await lock.setEnabled(true);
      await lock.load();
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        builder: (context, child) => AppLockGate(lock: lock, actions: actions, child: child!),
        home: const Scaffold(body: TextField()),
      ));
      await tester.pumpAndSettle();
    }

    setUp(() {
      actions
        ..biometricOk = false
        ..signedIn = true
        ..prompts = 0
        ..signOuts = 0
        ..resets = 0;
    });

    Future<void> enter(WidgetTester tester, String pin) async {
      for (final d in pin.split('')) {
        await tester.ensureVisible(find.text(d));
        await tester.tap(find.text(d));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
    }

    testWidgets('hides the app until the right PIN, keeping what was typed', (tester) async {
      await AppLockService.savePin('1234');
      await pumpApp(tester);
      expect(find.text('SmartNotes is locked'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(actions.prompts, 1);

      await enter(tester, '9999');
      expect(lock.locked, isTrue);
      await enter(tester, '1234');
      expect(find.byType(TextField), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'half written');
      background(const Duration(minutes: 2));
      await tester.pumpAndSettle();
      expect(find.text('half written'), findsNothing);
      await enter(tester, '1234');
      expect(find.text('half written'), findsOneWidget);
    });

    testWidgets('a fingerprint or face unlocks by itself', (tester) async {
      actions.biometricOk = true;
      await pumpApp(tester);
      expect(lock.locked, isFalse);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('back does not move behind the lock', (tester) async {
      await pumpApp(tester);
      expect(await lock.didPopRoute(), isTrue);
      lock.unlock();
      expect(await lock.didPopRoute(), isFalse);
    });

    testWidgets('a forgotten PIN is reset by signing out, after confirming', (tester) async {
      await pumpApp(tester);
      await tester.ensureVisible(find.text('Forgot PIN?'));
      await tester.tap(find.text('Forgot PIN?'));
      await tester.pumpAndSettle();
      expect(actions.signOuts, 0);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(actions.signOuts, 1);
      expect(actions.resets, 1);
      expect(lock.locked, isFalse);
    });

    testWidgets('without an account the phone passcode resets it', (tester) async {
      actions.signedIn = false;
      await pumpApp(tester);
      await tester.ensureVisible(find.text('Forgot PIN?'));
      await tester.tap(find.text('Forgot PIN?'));
      await tester.pumpAndSettle();
      expect(actions.signOuts, 0);
      expect(actions.resets, 1);
    });
  });
}
