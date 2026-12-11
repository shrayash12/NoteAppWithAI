import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartnotes_app/backup/backup_controller.dart';
import 'package:smartnotes_app/backup/backup_crypto.dart';
import 'package:smartnotes_app/backup/backup_data.dart';
import 'package:smartnotes_app/backup/backup_keys.dart';
import 'package:smartnotes_app/backup/backup_policy.dart';
import 'package:smartnotes_app/backup/backup_service.dart';
import 'package:smartnotes_app/backup/backup_stack.dart';
import 'package:smartnotes_app/backup/restore_service.dart';
import 'package:smartnotes_app/providers/notes_provider.dart';
import 'package:smartnotes_app/screens/backup_screen.dart';

import 'fakes.dart';

const _fast = Argon2Settings(memoryKiB: 64, iterations: 1, parallelism: 1);

void main() {
  late FakeCloud cloud;
  late MemoryTarget target;
  late FakeSource source;
  late BackupController controller;
  late NotesProvider notes;

  Future<void> pump(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({'notifications': false});
    cloud = FakeCloud()..signedInAs = 'alice';
    target = MemoryTarget();
    source = FakeSource(BackupData(notes: [makeNote('n1', title: 'Groceries')]));
    notes = NotesProvider();
    controller = BackupController(
      scheduleBackground: false,
      stackFactory: (uid) async {
        final keys = BackupKeyManager(
            cloud: cloud, store: MemoryKeyStore(), crypto: BackupCrypto(argon2: _fast));
        final service = BackupService(
          cloud: cloud,
          keys: keys,
          sourceFor: (_) => source,
          connectivity: FakeConnectivity(),
          attachments: MemoryAttachments(),
          appVersion: 'test',
          deviceName: 'Test phone',
          policy: const BackupPolicy(quietPeriod: Duration(minutes: 30)),
        );
        final restore = RestoreService(cloud: cloud, keys: keys, target: target);
        await service.start(uid);
        return BackupStack(cloud, keys, service, restore);
      },
    );
    addTearDown(controller.detach);
    await tester.runAsync(() => controller.attach('alice', notes));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<NotesProvider>.value(value: notes),
        ChangeNotifierProvider<BackupController>.value(value: controller),
      ],
      child: const MaterialApp(home: BackupScreen()),
    ));
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// Real file and crypto work doesn't move with the test clock, so wait in
  /// real time, up to [seconds], until [done] (or just a moment if null).
  Future<void> settle(WidgetTester tester, {bool Function()? done, int seconds = 10}) async {
    final end = DateTime.now().add(Duration(seconds: seconds));
    do {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump();
      if (done != null && done()) break;
    } while (done != null && DateTime.now().isBefore(end));
    await tester.pump(const Duration(milliseconds: 100));
  }

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  testWidgets('before set-up it asks for a recovery key and does not offer a backup', (tester) async {
    await pump(tester);
    expect(find.text('Not backed up yet'), findsOneWidget);
    expect(find.text('Set up recovery key'), findsOneWidget);
    await tester.tap(find.text('Back Up Now'));
    await settle(tester);
    expect(find.text('Create recovery key'), findsOneWidget); // sent to set-up
    expect(cloud.records, isEmpty);
  });

  testWidgets('recovery key set-up: must be confirmed by typing, then backups work', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Set up recovery key'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {});
    await tester.tap(find.text('Create recovery key'));
    await settle(tester, done: () => seen(find.byType(SelectableText)));

    // The key is shown, with the warning, and can't be skipped without ticking the box.
    expect(find.textContaining('cannot be opened by anyone'), findsWidgets);
    final continueButton = find.widgetWithText(FilledButton, 'Continue');
    expect(tester.widget<FilledButton>(continueButton).onPressed, isNull);

    // Read the key from the screen the way a person would write it down.
    final shown = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .first
        .data!
        .replaceAll(RegExp(r'\s+'), '-');
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.ensureVisible(continueButton);
    await tester.tap(continueButton);
    await tester.pumpAndSettle();

    // Nothing is saved yet.
    expect(cloud.envelopes, isEmpty);

    // A wrong key is refused with a clear message.
    await tester.enterText(find.byType(TextField), 'AAAA-BBBB');
    await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
    await settle(tester, done: () => seen(find.textContaining('too short or too long')));
    expect(find.textContaining('too short or too long'), findsOneWidget);
    expect(cloud.envelopes, isEmpty);

    // The right key finishes set-up.
    await tester.enterText(find.byType(TextField), shown);
    await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
    await settle(tester, done: () => seen(find.text('Backups are protected')));
    expect(find.text('Backups are protected'), findsOneWidget);
    expect(cloud.envelopes.keys, ['alice']);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(controller.keyState, KeyState.ready);
  });

  testWidgets('leaving the key screen half way asks first and saves nothing', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Set up recovery key'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create recovery key'));
    await settle(tester, done: () => seen(find.byType(SelectableText)));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Leave without finishing?'), findsOneWidget);
    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();
    expect(cloud.envelopes, isEmpty);
    expect(find.text('Security & Backup'), findsOneWidget);
  });

  testWidgets('Back Up Now stores a backup and only then says completed', (tester) async {
    await pump(tester);
    await tester.runAsync(() async {
      final pending = await controller.keys!.beginSetup('alice');
      await controller.keys!.confirmSetup('alice', pending, pending.text);
      await controller.refreshKeyState();
    });
    await tester.pump();
    expect(find.text('Not backed up yet'), findsOneWidget);
    await tester.tap(find.text('Back Up Now'));
    await settle(tester, done: () => seen(find.text('Backup completed')));
    expect(find.text('Backup completed'), findsOneWidget);
    expect(cloud.records['alice']!.values.single.isComplete, isTrue);
    expect(cloud.calls.last, startsWith('complete'));
    // Backing up again with nothing changed says so and makes no duplicate.
    await tester.tap(find.text('Back Up Now'));
    await settle(tester);
    expect(cloud.records['alice']!.length, 1);
  });

  testWidgets('a backup upload that fails is shown as failed, never completed', (tester) async {
    await pump(tester);
    await tester.runAsync(() async {
      final pending = await controller.keys!.beginSetup('alice');
      await controller.keys!.confirmSetup('alice', pending, pending.text);
      await controller.refreshKeyState();
    });
    cloud.failUpload = true;
    await tester.pump();
    await tester.tap(find.text('Back Up Now'));
    await settle(tester, done: () => seen(find.textContaining('No internet connection')));
    expect(find.text('Backup completed'), findsNothing);
    expect(find.textContaining('No internet connection'), findsOneWidget);
  });

  testWidgets('restore: choose a backup, review, confirm, notes come back', (tester) async {
    await pump(tester);
    await tester.runAsync(() async {
      final pending = await controller.keys!.beginSetup('alice');
      await controller.keys!.confirmSetup('alice', pending, pending.text);
      await controller.refreshKeyState();
      await controller.service!.backUp();
    });
    await tester.pump();
    await tester.tap(find.text('Restore Backup'));
    await settle(tester, done: () => seen(find.byIcon(Icons.backup_outlined)));
    expect(find.text('Choose a backup'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.backup_outlined));
    await settle(tester, done: () => seen(find.textContaining('Nothing on this phone has changed yet')));
    expect(find.textContaining('Nothing on this phone has changed yet'), findsOneWidget);
    expect(find.textContaining('1 notes will be added'), findsOneWidget);
    expect(target.notes, isEmpty); // still nothing written before confirming
    await tester.tap(find.widgetWithText(FilledButton, 'Restore'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Restore').last);
    await settle(tester, done: () => seen(find.text('Restore completed')));
    expect(find.text('Restore completed'), findsOneWidget);
    expect(target.notes['n1']!.title, 'Groceries');
    controller.detach(); // stops the quiet-period timer started by the note change
    await tester.pump();
  });
}
