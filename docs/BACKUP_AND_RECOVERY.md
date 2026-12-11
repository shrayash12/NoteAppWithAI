# Backups, restore and the recovery key

This describes what is built, how it behaves, and what still has to be done
outside the code (Firebase rules, deployment). Code is in `lib/backup/`.

## What a backup is

One encrypted file per backup, plus one small record describing it.

| Part | Where | Contains |
| --- | --- | --- |
| Backup file `backups/{uid}/{backupId}.snbk` | Cloud Storage | Encrypted notes, notes in Recently Deleted, version history, attachments (photos, voice, scans, PDFs), a few settings |
| Backup record `users/{uid}/backups/{backupId}` | Firestore | id, owner, date, size, note and attachment counts, app version, SHA-256 of the file, which key opens it, status. **No note text.** |
| Locked master key `users/{uid}/security/backupKey` | Firestore | The master key encrypted by the recovery key (Argon2id + AES-256-GCM), plus the Argon2 settings and salt. Unreadable without the recovery key. |

Not backed up: app lock / biometric settings, notification permission,
authentication tokens, caches.

Backup and sync are separate. Sync keeps devices current; a backup is a
restorable copy. A backup is shown as "Backup completed" only after (1) the
file is in storage, (2) its stored size equals the local size, and (3) the
server has accepted the "complete" record (done in a transaction, so it fails
instead of queueing when offline).

## Encryption

* Master key: 256 random bits (`Random.secure()`), kept only in the phone's
  secure storage (iOS Keychain, "this device only"; Android Keystore through
  `flutter_secure_storage`).
* Recovery key: 160 random bits (`Random.secure()`), shown as 36 characters
  (`XXXX-XXXX-…`), the last 4 are a check so typos are caught before anything
  is decrypted. Never stored, never uploaded, never logged.
* Master key is locked with the recovery key: Argon2id (19 MiB, 2 passes, 1
  lane, random 16-byte salt, settings saved with the key so they can be raised
  later) then AES-256-GCM with a random 96-bit nonce and the key id as
  associated data.
* Each backup gets its own random 256-bit data key, locked with the master key.
  The file is AES-256-GCM in 1 MiB chunks. The chunk number and an
  "is last chunk" flag are authenticated, together with a digest of the file
  header, so chunks cannot be reordered, repeated, dropped, truncated or moved
  to another backup. Chunk nonces are counters, which is safe because no data
  key is ever used for two backups.
* All of it uses the audited `cryptography` package. No hand-written ciphers.

### Is this end-to-end encrypted?

**The backups are**: they are encrypted on the phone before upload and the
server never has the recovery key or master key. **The rest of the app is
not**: your live notes are stored in Firestore as plain data so that sync and
AI features work, so SmartNotes as a whole must not be described as
end-to-end encrypted.

### If everything is lost

If you lose the recovery key *and* every phone that holds the master key, the
backups cannot be opened by anyone, including us. This is by design; there is
no server-held copy. Your live synced notes are unaffected (sign in as usual).
A phone that still holds the master key can make a new recovery key.

Signing in and the recovery key are separate: the recovery key never signs
anyone in, and signing in alone does not unlock backups.

## Replacing the recovery key

Needs a phone that already holds the master key. A new recovery key is made
for the *same* master key (so old backups still open). The old key keeps
working until the person has typed the new one correctly and the app has
verified it opens the new locked key; only then is the cloud copy replaced.
The old key then stops working.

Not implemented: rotating the master key itself (re-encrypting old backups).

## When backups run

* About 2 minutes after the last change (a quiet period, so typing never causes
  a backup) and at least 6 hours after the previous backup.
* When the app opens, if due; once a day by a background job; and on "Back Up
  Now".
* Nothing runs until a recovery key is set up.
* Unchanged data is not backed up again (a fingerprint of everything a backup
  holds is compared). A retry of the same data reuses the same backup id, so a
  failed upload never leaves duplicates.
* "Back up on Wi-Fi only" is a setting. "Back Up Now" can override it once.
* Edits during a backup don't break it: the backup works from one consistent
  copy of the notes.
* Changes that are not yet synced are included, because the backup is made
  from the phone's own copy.

### Android / iOS

* **Android**: WorkManager periodic job (daily, needs a network). Android may
  delay it (Doze, battery saver); the minimum interval is 15 minutes.
* **iOS**: BGTaskScheduler through the `workmanager` plugin. iOS decides if
  and when it runs, from usage, battery and network. It can be skipped for
  days. The app therefore also backs up when opened.
* Neither is guaranteed. A closed app that is never opened may not back up.
* Uploads are retried from the start after a failure. They are **not**
  resumed across app restarts (the Firebase SDK retries within a session).

## Retention

Newest 10 backups always stay. Any backup newer than 30 days stays too.
Older ones beyond the newest 10 are removed after a successful backup.
Unfinished uploads older than 1 day are removed. Change in
`BackupPolicy` (`lib/backup/backup_policy.dart`). People can also delete a
backup by hand.

## Restore

1. Choose a backup (list is from the account's own records).
2. If this phone lacks the key, ask for the recovery key.
3. Download, check the SHA-256, decrypt into a private temp folder, check every
   entry's SHA-256, parse every note. A file for another account, a bad id or
   a damaged entry is refused. **Nothing on the phone has changed yet.**
4. Show what would happen (add / update / keep / move to Recently Deleted) in
   *Merge* (default) or *Replace*, and warn about notes newer on the phone.
5. Ask for confirmation. In Replace mode, make a fresh backup of the phone
   first (if online).
6. Apply: older text goes to Version History first; Replace moves notes the
   backup lacks to Recently Deleted (never deletes them); newer notes on the
   phone are kept in Merge mode, with the backup copy saved in their Version
   History. Attachments are saved on the phone and uploaded later by the
   existing attachment sync.
7. Writes go through the same Firestore path as normal edits, so the phone is
   updated immediately, the existing sync sends the rest later, and each
   overwrite carries the revision it was based on, so a change made on
   another device meanwhile is caught by the existing conflict detection
   instead of being overwritten.

Restoring twice does nothing the second time. An interrupted restore leaves a
marker; the Backup screen offers to run it again.

## Manual configuration still needed (nothing here is deployed)

1. **Cloud Storage rules**: merge `storage.rules.recommended` into the deployed
   Storage rules. Without a rule allowing `backups/{uid}/…` for the owner,
   uploads will fail with "permission denied".
2. **Firestore rules**: check the deployed rules allow the owner to read/write
   `users/{uid}/backups/*` and `users/{uid}/security/backupKey`
   (`firestore.rules.recommended` does).
3. **Storage cost**: backups use the project's Cloud Storage; Firebase
   Storage on new projects requires the Blaze plan. Each backup includes all
   attachments, so size grows with them.
4. **iOS**: Background Modes ("Background fetch") is declared in Info.plist and
   the task id `smartnotes.backup.periodic` is registered in `AppDelegate.swift`.
   Enable the *Background Modes → Background fetch* capability on the App ID if
   it is not already enabled.
5. **App version string**: `kAppVersion` in `lib/backup/backup_stack.dart`
   mirrors `pubspec.yaml`; update it with the version.
6. No new Cloud Function is required. The `onNoteWritten` conflict function from
   the sync work still needs to be deployed for conflict detection.

## Known limitations

* Backup screens are English only; the rest of the app is translated.
* The recovery key screen does not block screenshots.
* No master-key rotation.
* No resume of an interrupted upload across restarts.
* The Firebase security rules in this repo are written but untested against the
  Firebase emulator, and not deployed.
* A restore needs the internet to download the backup, and reads the notes
  from the server at that moment. If the connection drops between that read and
  the writes, a note that exists only on the server could be re-created from the
  backup copy. This window is small and requires a drop at that exact moment.
* The `onNoteWritten` conflict function sees restored notes as ordinary edits.
