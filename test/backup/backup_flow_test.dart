import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartnotes_app/backup/backup_crypto.dart';
import 'package:smartnotes_app/backup/backup_data.dart';
import 'package:smartnotes_app/backup/backup_keys.dart';
import 'package:smartnotes_app/backup/backup_models.dart';
import 'package:smartnotes_app/backup/backup_policy.dart';
import 'package:smartnotes_app/backup/backup_service.dart';
import 'package:smartnotes_app/backup/recovery_key.dart';
import 'package:smartnotes_app/backup/restore_planner.dart';
import 'package:smartnotes_app/backup/restore_service.dart';
import 'package:smartnotes_app/models/note.dart';
import 'package:smartnotes_app/models/note_version.dart';

import 'fakes.dart';

const _fast = Argon2Settings(memoryKiB: 64, iterations: 1, parallelism: 1);

/// One simulated phone: its own key storage, notes and services, sharing the
/// cloud with the other phones.
class Phone {
  Phone(this.cloud, {required this.uid, this.clock}) {
    keys = BackupKeyManager(cloud: cloud, store: store, crypto: BackupCrypto(argon2: _fast));
    source = FakeSource(const BackupData(notes: []));
    backup = BackupService(
      cloud: cloud,
      keys: keys,
      sourceFor: (_) => source,
      connectivity: net,
      attachments: attachments,
      appVersion: '1.0.0',
      deviceName: 'Test phone',
      clock: clock,
      policy: const BackupPolicy(quietPeriod: Duration(milliseconds: 40)),
    );
    restore = RestoreService(
      cloud: cloud,
      keys: keys,
      target: target,
      deviceName: 'Test phone',
      clock: clock,
    );
  }

  final FakeCloud cloud;
  final String uid;
  final DateTime Function()? clock;
  final store = MemoryKeyStore();
  final net = FakeConnectivity();
  final attachments = MemoryAttachments();
  final target = MemoryTarget();
  late final BackupKeyManager keys;
  late final FakeSource source;
  late final BackupService backup;
  late final RestoreService restore;

  void setNotes(List<Note> notes, {Map<String, List<NoteVersion>>? versions}) =>
      source.data = BackupData(
          notes: notes, versions: versions ?? {}, settings: const {'darkMode': true});

  /// Sets up the recovery key; returns what the person would have written down.
  String? recoveryText;

  Future<String> setUpKey() async {
    final pending = await keys.beginSetup(uid);
    await keys.confirmSetup(uid, pending, pending.text);
    return recoveryText = pending.text;
  }
}

void main() {
  late FakeCloud cloud;
  late Directory temp;

  setUp(() {
    SharedPreferences.setMockInitialValues({'notifications': false});
    cloud = FakeCloud()..signedInAs = 'alice';
    temp = Directory.systemTemp.createTempSync('flow_test');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Phone phone({String uid = 'alice', DateTime Function()? clock}) =>
      Phone(cloud, uid: uid, clock: clock);

  group('recovery key set-up', () {
    test('needs the key to be typed back, and saves nothing before that', () async {
      final p = phone();
      final pending = await p.keys.beginSetup('alice');
      expect(cloud.envelopes, isEmpty);
      expect(await p.keys.hasLocalKey('alice'), isFalse);
      await expectLater(p.keys.confirmSetup('alice', pending, 'WRONG'),
          throwsA(isA<BackupException>()));
      expect(cloud.envelopes, isEmpty);
      await p.keys.confirmSetup('alice', pending, pending.text.toLowerCase());
      expect(cloud.envelopes.keys, ['alice']);
      expect(await p.keys.state('alice'), KeyState.ready);
    });

    test('a different valid key is refused', () async {
      final p = phone();
      final pending = await p.keys.beginSetup('alice');
      final other = RecoveryKey.format(RecoveryKey.generateBytes());
      await expectLater(
          p.keys.confirmSetup('alice', pending, other),
          throwsA(isA<BackupException>().having((e) => e.problem, 'problem',
              BackupProblem.wrongRecoveryKey)));
    });

    test('the recovery key and master key are never uploaded or stored in plain text', () async {
      final p = phone();
      final text = await p.setUpKey();
      final master = await p.keys.masterKey('alice');
      final uploaded = cloud.envelopes['alice']!.toMap().toString();
      final stored = p.store.data.values.join();
      expect(uploaded.contains(text), isFalse);
      expect(uploaded.contains(text.replaceAll('-', '')), isFalse);
      expect(stored.contains(text), isFalse);
      expect(stored.contains(text.replaceAll('-', '')), isFalse);
      expect(master, isNotNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().any((k) => k.contains('recovery')), isFalse);
    });

    test('an account that already has a key cannot start a second set-up', () async {
      final a = phone();
      await a.setUpKey();
      final b = phone();
      await expectLater(b.keys.beginSetup('alice'), throwsA(isA<BackupException>()));
    });
  });

  group('backing up', () {
    test('1/2/4. an automatic backup stores a complete encrypted record', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1', content: 'secret words')]);
      await p.backup.start('alice');
      expect(await p.backup.backUp(manual: false), BackupOutcome.done);
      final record = cloud.records['alice']!.values.single;
      expect(record.isComplete, isTrue);
      expect(record.noteCount, 1);
      expect(record.userId, 'alice');
      expect(record.checksum, isNotEmpty);
      expect(p.backup.status, BackupStatus.completed);
      expect(p.backup.lastSuccess, isNotNull);
      // The stored file reveals nothing readable.
      final stored = cloud.files['alice']!.values.single;
      expect(String.fromCharCodes(stored).contains('secret words'), isFalse);
      expect(String.fromCharCodes(stored).contains('n1'), isFalse);
    });

    test('"complete" is only written after the file is stored', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      await p.backup.backUp();
      final order = cloud.calls.map((c) => c.split(' ').first).toList();
      expect(order, ['begin', 'upload', 'complete']);
    });

    test('3. backup waits for the internet instead of failing, then runs', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      p.net.online = false;
      expect(await p.backup.backUp(manual: false), BackupOutcome.skipped);
      expect(p.backup.status, BackupStatus.waitingForInternet);
      expect(cloud.records, isEmpty);
      p.net.online = true;
      expect(await p.backup.backUp(manual: false), BackupOutcome.done);
    });

    test('2. a note made offline is in the next backup', () async {
      final p = phone();
      await p.setUpKey();
      await p.backup.start('alice');
      p.net.online = false;
      p.setNotes([makeNote('offline-note', title: 'made offline')]);
      expect(await p.backup.backUp(), BackupOutcome.skipped);
      p.net.online = true;
      await p.backup.backUp();
      final info = cloud.records['alice']!.values.single;
      final staged = await _stage(p, info);
      expect(staged.notes.single.title, 'made offline');
      await p.restore.discard(staged);
    });

    test('5. a failed upload is retried with the same id: one record, no duplicates', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      cloud.uploadsFailBeforeSuccess = 2;
      expect(await p.backup.backUp(), BackupOutcome.failed);
      expect(p.backup.problem, BackupProblem.noInternet);
      expect(await p.backup.backUp(), BackupOutcome.failed);
      expect(await p.backup.backUp(), BackupOutcome.done);
      expect(cloud.records['alice']!.length, 1);
      expect(cloud.files['alice']!.length, 1);
      expect(cloud.calls.where((c) => c.startsWith('complete')).length, 1);
    });

    test('a failure is never shown as completed', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      cloud.failUpload = true;
      await p.backup.backUp();
      expect(p.backup.status, isNot(BackupStatus.completed));
      expect(p.backup.lastSuccess, isNull);
      expect(cloud.records['alice']!.values.single.isComplete, isFalse);
    });

    test('6. Back Up Now twice with no changes makes one backup', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      expect(await p.backup.backUp(), BackupOutcome.done);
      expect(await p.backup.backUp(), BackupOutcome.upToDate);
      expect(cloud.records['alice']!.length, 1);
    });

    test('a missing attachment is reported with its reason, and only retryable ones are retried', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([
        makeNote('here', voice: '/old/phone/a.m4a'),
        makeNote('cloud', voice: 'https://example.test/o/voice_notes%2Fb.m4a?alt=media'),
      ]);
      await p.backup.start('alice');
      expect(await p.backup.backUp(), BackupOutcome.done);
      expect(
          {for (final m in p.backup.missing) m.noteId: m.reason},
          {'here': MissingReason.notOnPhone, 'cloud': MissingReason.download});

      // The download works now: Back Up Now tries again though no note changed.
      p.attachments.byName['voice_notes%2Fb.m4a'] = Uint8List.fromList([1]);
      expect(await p.backup.backUp(), BackupOutcome.done);
      expect(p.backup.missing.map((m) => m.noteId), ['here']);

      // A file that simply isn't on this phone doesn't cause repeat backups.
      expect(await p.backup.backUp(), BackupOutcome.upToDate);
      expect(cloud.records['alice']!.length, 2);
    });

    test('7. changes make a new backup point; several are kept', () async {
      final p = phone();
      await p.setUpKey();
      await p.backup.start('alice');
      for (var i = 1; i <= 3; i++) {
        p.setNotes([for (var n = 0; n < i; n++) makeNote('n$n')]);
        expect(await p.backup.backUp(), BackupOutcome.done);
      }
      expect(cloud.records['alice']!.length, 3);
      expect(p.backup.history.length, 3);
      expect(p.backup.history.first.noteCount, 3);
    });

    test('edits during a backup are not half in it', () async {
      final p = phone();
      await p.setUpKey();
      final before = [makeNote('n1', content: 'before')];
      p.setNotes(before);
      await p.backup.start('alice');
      final run = p.backup.backUp();
      p.setNotes([makeNote('n1', content: 'after edit')]); // edit while it runs
      await run;
      final staged = await _stage(p, cloud.records['alice']!.values.single);
      expect(['before', 'after edit'], contains(staged.notes.single.content));
      await p.restore.discard(staged);
    });

    test('only one backup runs at a time', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      final results = await Future.wait([p.backup.backUp(), p.backup.backUp()]);
      expect(results.where((r) => r == BackupOutcome.done).length, 1);
      expect(cloud.records['alice']!.length, 1);
    });

    test('Wi-Fi only: waits on mobile data unless allowed once', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      await p.backup.setWifiOnly(true);
      p.net.wifi = false;
      expect(await p.backup.backUp(), BackupOutcome.skipped);
      expect(p.backup.problem, BackupProblem.wifiOnly);
      expect(await p.backup.backUp(overrideWifiOnly: true), BackupOutcome.done);
    });

    test('no recovery key yet: nothing is uploaded', () async {
      final p = phone();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      expect(await p.backup.backUp(), BackupOutcome.skipped);
      expect(p.backup.problem, BackupProblem.recoveryNotSetUp);
      expect(cloud.records, isEmpty);
    });

    test('typing causes no backups: changes are batched after a quiet period', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      for (var i = 0; i < 20; i++) {
        p.setNotes([makeNote('n1', content: 'typing $i')]);
        p.backup.onDataChanged();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(cloud.records, isEmpty); // still typing
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(cloud.records['alice']!.length, 1);
    });

    test('automatic backup off: changes are not uploaded by the timer', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('n1')]);
      await p.backup.start('alice');
      await p.backup.setAuto(false);
      p.backup.onDataChanged();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(cloud.records, isEmpty);
      expect(await p.backup.runScheduledCheck(), BackupOutcome.skipped);
    });

    test('old backups are removed only beyond the retention policy', () async {
      DateTime now = DateTime.utc(2026, 1, 1);
      final p = phone(clock: () => now);
      await p.setUpKey();
      await p.backup.start('alice');
      for (var i = 0; i < 14; i++) {
        p.setNotes([makeNote('n$i')]);
        await p.backup.backUp();
        now = now.add(const Duration(days: 4)); // 14 backups over 56 days
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final left = (await cloud.listBackups('alice'));
      // newest 10 always stay; older ones stay while younger than 30 days
      expect(left.length, greaterThanOrEqualTo(10));
      expect(left.length, lessThan(14));
      expect(left.first.createdAt.isAfter(left.last.createdAt), isTrue);
    });
  });

  group('restoring', () {
    Future<(Phone, BackupInfo)> backedUp(List<Note> notes,
        {Map<String, List<NoteVersion>>? versions}) async {
      final p = phone();
      await p.setUpKey();
      p.setNotes(notes, versions: versions);
      await p.backup.start('alice');
      await p.backup.backUp();
      return (p, cloud.records['alice']!.values.last);
    }

    test('8. restores the latest backup onto an empty phone', () async {
      final (a, info) = await backedUp([makeNote('n1', content: 'one'), makeNote('n2', content: 'two')]);
      final b = phone();
      final key = await _recoveryOf(a);
      await b.keys.unlock('alice', key);
      final staged = await b.restore.stage('alice', info);
      final plan = await b.restore.plan(staged, RestoreMode.merge);
      expect((plan.toAdd, plan.toUpdate, plan.newerHere), (2, 0, 0));
      final result = await b.restore.apply('alice', staged, plan);
      expect(result.added, 2);
      expect(b.target.notes['n1']!.content, 'one');
      expect(b.target.settings['darkMode'], true);
      expect(b.restore.status, BackupStatus.restoreCompleted);
    });

    test('9. restores an older backup point', () async {
      final p = phone();
      await p.setUpKey();
      await p.backup.start('alice');
      p.setNotes([makeNote('n1', content: 'v1')]);
      await p.backup.backUp();
      final first = cloud.records['alice']!.values.single;
      p.setNotes([makeNote('n1', content: 'v2', updated: DateTime.utc(2026, 7, 1))]);
      await p.backup.backUp();
      expect(cloud.records['alice']!.length, 2);
      final staged = await _stage(p, first);
      expect(staged.notes.single.content, 'v1');
      await p.restore.discard(staged);
    });

    test('preserves timestamps, trash state, versions and attachments', () async {
      final created = DateTime.utc(2025, 3, 3, 3, 3, 3);
      final updated = DateTime.utc(2026, 2, 2, 2, 2, 2);
      final deleted = DateTime.utc(2026, 5, 5);
      final notes = [
        makeNote('voice1', voice: '/old/phone/rec_1.m4a', updated: updated)
            .copyWith(createdAt: created, isPinned: true, isFavorite: true, tags: ['a', 'b']),
        makeNote('gone', deleted: deleted, updated: updated),
      ];
      final versions = {
        'voice1': [
          NoteVersion(
              id: 'ver1',
              noteId: 'voice1',
              title: 'Old',
              content: 'old text',
              createdAt: DateTime.utc(2026, 1, 5))
        ]
      };
      final p = phone();
      await p.setUpKey();
      p.attachments.byName['rec_1.m4a'] = Uint8List.fromList([1, 2, 3, 4]);
      p.setNotes(notes, versions: versions);
      await p.backup.start('alice');
      await p.backup.backUp();
      final info = cloud.records['alice']!.values.single;
      expect(info.attachmentCount, 1);
      expect(info.trashedCount, 1);
      expect(info.versionCount, 1);

      final fresh = phone();
      await fresh.keys.unlock('alice', await _recoveryOf(p));
      final staged = await fresh.restore.stage('alice', info);
      await fresh.restore.apply('alice', staged, await fresh.restore.plan(staged, RestoreMode.merge));
      final v = fresh.target.notes['voice1']!;
      expect(v.createdAt.toUtc(), created);
      expect(v.updatedAt.toUtc(), updated);
      expect(v.isPinned && v.isFavorite, isTrue);
      expect(v.tags, ['a', 'b']);
      expect(v.voicePath, '/phone/rec_1.m4a');
      expect(fresh.target.files['rec_1.m4a'], [1, 2, 3, 4]);
      expect(fresh.target.notes['gone']!.deletedAt!.toUtc(), deleted);
      expect(fresh.target.versions['voice1']!['ver1']!.content, 'old text');
    });

    test('19. restoring the same backup twice changes nothing the second time', () async {
      final (a, info) = await backedUp([makeNote('n1'), makeNote('n2')]);
      final b = phone();
      await b.keys.unlock('alice', await _recoveryOf(a));
      for (final expectedAdds in [2, 0]) {
        final staged = await b.restore.stage('alice', info);
        final plan = await b.restore.plan(staged, RestoreMode.merge);
        expect(plan.toAdd, expectedAdds);
        await b.restore.apply('alice', staged, plan);
      }
      expect(b.target.notes.length, 2);
    });

    test('10. an interrupted restore is noticed and can be run again without duplicates', () async {
      final (a, info) = await backedUp([makeNote('n1'), makeNote('n2')]);
      final b = phone();
      await b.keys.unlock('alice', await _recoveryOf(a));
      b.target.failWith = StateError('app was killed');
      var staged = await b.restore.stage('alice', info);
      await expectLater(
          b.restore.apply('alice', staged, await b.restore.plan(staged, RestoreMode.merge)),
          throwsA(isA<StateError>()));
      expect(b.restore.status, BackupStatus.restoreFailed);
      expect(await RestoreService.wasInterrupted('alice'), isTrue);
      expect(b.target.notes, isEmpty); // nothing half-written
      b.target.failWith = null;
      staged = await b.restore.stage('alice', info);
      await b.restore.apply('alice', staged, await b.restore.plan(staged, RestoreMode.merge));
      expect(b.target.notes.length, 2);
      expect(await RestoreService.wasInterrupted('alice'), isFalse);
    });

    test('18. notes that are newer here are kept (merge) and the backup copy is saved as a version', () async {
      final (a, info) = await backedUp([makeNote('n1', content: 'old text', updated: DateTime.utc(2026, 3, 1))]);
      final b = phone();
      await b.keys.unlock('alice', await _recoveryOf(a));
      b.target.notes['n1'] = makeNote('n1', content: 'NEWER here', updated: DateTime.utc(2026, 9, 1));
      final staged = await b.restore.stage('alice', info);
      final plan = await b.restore.plan(staged, RestoreMode.merge);
      expect(plan.newerHere, 1);
      expect(plan.changesAnything, isFalse);
      final result = await b.restore.apply('alice', staged, plan);
      expect(b.target.notes['n1']!.content, 'NEWER here');
      expect(result.keptNewer, 1);
      expect(b.target.versions['n1']!.values.single.content, 'old text');
    });

    test('18b. replace overwrites newer notes but saves what was there', () async {
      final (a, info) = await backedUp([makeNote('n1', content: 'from backup', updated: DateTime.utc(2026, 3, 1))]);
      final b = phone();
      await b.keys.unlock('alice', await _recoveryOf(a));
      b.target.notes['n1'] = makeNote('n1', content: 'NEWER here', updated: DateTime.utc(2026, 9, 1));
      b.target.notes['only-here'] = makeNote('only-here', content: 'not in backup');
      final staged = await b.restore.stage('alice', info);
      final plan = await b.restore.plan(staged, RestoreMode.replace);
      expect((plan.newerHere, plan.toTrash), (1, 1));
      await b.restore.apply('alice', staged, plan);
      expect(b.target.notes['n1']!.content, 'from backup');
      expect(b.target.versions['n1']!.values.single.content, 'NEWER here'); // recoverable
      expect(b.target.notes['only-here']!.isDeleted, isTrue); // trash, not deleted
    });

    test('merge never removes anything', () async {
      final (a, info) = await backedUp([makeNote('n1')]);
      final b = phone();
      await b.keys.unlock('alice', await _recoveryOf(a));
      b.target.notes['mine'] = makeNote('mine');
      final staged = await b.restore.stage('alice', info);
      await b.restore.apply('alice', staged, await b.restore.plan(staged, RestoreMode.merge));
      expect(b.target.notes['mine']!.isDeleted, isFalse);
      expect(b.target.notes.length, 2);
    });

    test('11. a corrupted download is refused before anything changes', () async {
      final (a, info) = await backedUp([makeNote('n1')]);
      final b = phone();
      await b.keys.unlock('alice', await _recoveryOf(a));
      cloud.corruptDownloads = true;
      await expectLater(
          b.restore.stage('alice', info),
          throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.backupDamaged)));
      expect(b.target.notes, isEmpty);
      expect(b.target.writeCalls, 0);
      expect(b.restore.status, BackupStatus.restoreFailed);
    });

    test('11b. a damaged file whose checksum was also replaced is still caught by encryption', () async {
      final (a, info) = await backedUp([makeNote('n1')]);
      final b = phone();
      await b.keys.unlock('alice', await _recoveryOf(a));
      final stored = cloud.files['alice']![info.id]!;
      stored[stored.length - 5] ^= 1;
      final noChecksum = BackupInfo.fromMap(info.id, {...info.toMap(), 'checksum': ''}
        ..['createdAt'] = info.toMap()['createdAt']);
      await expectLater(b.restore.stage('alice', noChecksum), throwsA(isA<BackupException>()));
      expect(b.target.writeCalls, 0);
    });

    test('a temporary working folder is removed after staging fails or finishes', () async {
      final (a, info) = await backedUp([makeNote('n1')]);
      final b = phone();
      await b.keys.unlock('alice', await _recoveryOf(a));
      final before = _tempFolders();
      cloud.corruptDownloads = true;
      await expectLater(b.restore.stage('alice', info), throwsA(isA<BackupException>()));
      cloud.corruptDownloads = false;
      final staged = await b.restore.stage('alice', info);
      await b.restore.apply('alice', staged, await b.restore.plan(staged, RestoreMode.merge));
      expect(_tempFolders().difference(before), isEmpty);
    });

    test('21. restore with sync still pending reports it instead of claiming it is synced', () async {
      final (a, info) = await backedUp([makeNote('n1')]);
      final b = phone();
      await b.keys.unlock('alice', await _recoveryOf(a));
      b.target.pendingToReport = 3; // as when offline: saved here, waiting for server
      final staged = await b.restore.stage('alice', info);
      final result = await b.restore.apply('alice', staged, await b.restore.plan(staged, RestoreMode.merge));
      expect(result.waitingForServer, 3);
      expect(b.target.notes['n1'], isNotNull);
    });

    test('a note id that could escape its folder is rejected', () async {
      final p = phone();
      await p.setUpKey();
      p.setNotes([makeNote('../evil')]);
      await p.backup.start('alice');
      await p.backup.backUp();
      await expectLater(_stage(p, cloud.records['alice']!.values.single),
          throwsA(isA<BackupException>()));
    });
  });

  group('recovery key', () {
    test('12/16/17. a new phone (or a reinstall) unlocks with the recovery key and restores', () async {
      final old = phone();
      final key = await old.setUpKey();
      old.setNotes([makeNote('n1', content: 'precious')]);
      await old.backup.start('alice');
      await old.backup.backUp();

      final fresh = phone(); // empty key storage = new phone or reinstall
      expect(await fresh.keys.state('alice'), KeyState.needsRecoveryKey);
      await fresh.keys.unlock('alice', key);
      expect(await fresh.keys.state('alice'), KeyState.ready);
      final staged = await fresh.restore.stage('alice', cloud.records['alice']!.values.single);
      expect(staged.notes.single.content, 'precious');
      await fresh.restore.discard(staged);
    });

    test('13. a wrong recovery key is refused and nothing is stored on the phone', () async {
      final old = phone();
      await old.setUpKey();
      final fresh = phone();
      final wrong = RecoveryKey.format(RecoveryKey.generateBytes());
      await expectLater(
          fresh.keys.unlock('alice', wrong),
          throwsA(isA<BackupException>()
              .having((e) => e.problem, 'problem', BackupProblem.wrongRecoveryKey)));
      expect(await fresh.keys.state('alice'), KeyState.needsRecoveryKey);
      expect(fresh.store.data, isEmpty);
    });

    test('13b. a mistyped key is caught by its checksum before any decryption', () async {
      final old = phone();
      final key = await old.setUpKey();
      final fresh = phone();
      final typo = key.replaceFirst(key[0], key[0] == 'A' ? 'B' : 'A');
      await expectLater(
          fresh.keys.unlock('alice', typo),
          throwsA(isA<BackupException>().having((e) => e.detail, 'detail', 'badChecksum')));
    });

    test('14. key lost on every device: backups cannot be opened, live sync is untouched', () async {
      final old = phone();
      await old.setUpKey();
      old.setNotes([makeNote('n1')]);
      await old.backup.start('alice');
      await old.backup.backUp();
      final info = cloud.records['alice']!.values.single;

      final fresh = phone(); // no master key, and the recovery key is gone
      await expectLater(fresh.restore.stage('alice', info), throwsA(isA<BackupException>()));
      for (var i = 0; i < 3; i++) {
        await expectLater(
            fresh.keys.unlock('alice', RecoveryKey.format(RecoveryKey.generateBytes())),
            throwsA(isA<BackupException>()));
      }
      // The encrypted file is useless without the key.
      expect(cloud.files['alice']!.values.single.length, greaterThan(100));
    });

    test('15. replacing the key: old key stops working, new key works, old backups still open', () async {
      final a = phone();
      final oldKey = await a.setUpKey();
      a.setNotes([makeNote('n1', content: 'before replace')]);
      await a.backup.start('alice');
      await a.backup.backUp();
      final info = cloud.records['alice']!.values.single;

      final pending = await a.keys.beginReplace('alice');
      // Until confirmed, the old key still works.
      final stillOld = phone();
      await stillOld.keys.unlock('alice', oldKey);
      // A wrong confirmation keeps the old key valid.
      await expectLater(a.keys.confirmReplace('alice', pending, oldKey), throwsA(isA<BackupException>()));
      final tester = phone();
      await tester.keys.unlock('alice', oldKey);

      await a.keys.confirmReplace('alice', pending, pending.text);
      final b = phone();
      await expectLater(b.keys.unlock('alice', oldKey), throwsA(isA<BackupException>()));
      await b.keys.unlock('alice', pending.text);
      final staged = await b.restore.stage('alice', info); // same master key
      expect(staged.notes.single.content, 'before replace');
      await b.restore.discard(staged);
    });

    test('replacing the key needs a phone that already holds the master key', () async {
      final a = phone();
      await a.setUpKey();
      final fresh = phone();
      await expectLater(fresh.keys.beginReplace('alice'), throwsA(isA<BackupException>()));
    });

    test('signing in alone does not unlock backups', () async {
      final a = phone();
      await a.setUpKey();
      a.setNotes([makeNote('n1')]);
      await a.backup.start('alice');
      await a.backup.backUp();
      final fresh = phone(); // signed in as alice, but no key on this phone
      await fresh.backup.start('alice');
      expect(await fresh.backup.backUp(), BackupOutcome.skipped);
      expect(fresh.backup.problem, BackupProblem.needsRecoveryKey);
    });
  });

  group('other accounts', () {
    test('20. another account cannot list, download, delete or use the key of this one', () async {
      final a = phone();
      await a.setUpKey();
      a.setNotes([makeNote('n1')]);
      await a.backup.start('alice');
      await a.backup.backUp();
      final info = cloud.records['alice']!.values.single;

      cloud.signedInAs = 'mallory';
      final m = phone(uid: 'mallory');
      await expectLater(cloud.listBackups('alice'), throwsA(isA<PermissionDenied>()));
      await expectLater(cloud.getEnvelope('alice'), throwsA(isA<PermissionDenied>()));
      await expectLater(
          cloud.downloadFile('alice', info, File('${temp.path}/x')), throwsA(isA<PermissionDenied>()));
      await expectLater(cloud.deleteBackup('alice', info), throwsA(isA<PermissionDenied>()));
      await expectLater(m.restore.stage('mallory', info), throwsA(isA<BackupException>()));
      expect(cloud.records['alice']!.length, 1);
    });

    test('20b. a backup file taken from one account is refused by another, even with its key', () async {
      final a = phone();
      await a.setUpKey();
      a.setNotes([makeNote('n1')]);
      await a.backup.start('alice');
      await a.backup.backUp();
      final info = cloud.records['alice']!.values.single;

      // Bob somehow holds Alice's key and her file, and puts it in his own account.
      cloud.signedInAs = 'bob';
      final bob = phone(uid: 'bob');
      final master = await a.keys.masterKey('alice');
      bob.store.data['backup_master_key_bob'] = base64Encode(master!);
      bob.store.data['backup_master_key_id_bob'] = (await a.keys.keyId('alice'))!;
      cloud.records.putIfAbsent('bob', () => {})[info.id] =
          BackupInfo.fromMap(info.id, {...info.toMap(), 'userId': 'bob'});
      cloud.files.putIfAbsent('bob', () => {})[info.id] = cloud.files['alice']![info.id]!;
      await expectLater(
          bob.restore.stage('bob', cloud.records['bob']![info.id]!), throwsA(isA<BackupException>()));
      expect(bob.target.notes, isEmpty);
    });
  });
}

Set<String> _tempFolders() => {
      for (final e in Directory.systemTemp.listSync())
        if (e is Directory && e.path.contains('snotes_')) e.path
    };

Future<StagedRestore> _stage(Phone p, BackupInfo info) => p.restore.stage(p.uid, info);

Future<String> _recoveryOf(Phone p) async => p.recoveryText!;
