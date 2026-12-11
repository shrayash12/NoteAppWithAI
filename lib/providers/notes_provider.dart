import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import '../models/note.dart';
import '../models/note_version.dart';
import '../models/note_conflict.dart';
import '../models/sync_status.dart';
import '../services/network_monitor.dart';
import '../utils/device_identity.dart';
import '../utils/retention_policy.dart';
import '../utils/notification_service.dart';
import '../utils/local_files.dart';
import '../utils/file_helper.dart' as file_helper;
import '../utils/storage_helper.dart';
import '../services/attachment_sync_service.dart';

const _kGuestModeKey = 'guest_mode_enabled';
const _kGuestNotesKey = 'guest_notes';
const _kGuestBackupKey = 'guest_notes_backup';
const _kGuestVersionsKey = 'guest_versions';

enum SortOrder { newest, oldest, alphabetical }

class NoteFilter {
  final Set<NoteType> noteTypes;
  final bool? isPinned;
  final bool? isFavorite;
  final bool? isLocked;
  final SortOrder sortOrder;

  const NoteFilter({
    this.noteTypes = const {},
    this.isPinned,
    this.isFavorite,
    this.isLocked,
    this.sortOrder = SortOrder.newest,
  });

  NoteFilter copyWith({
    Set<NoteType>? noteTypes,
    bool? isPinned,
    bool? isFavorite,
    bool? isLocked,
    SortOrder? sortOrder,
    bool clearPinned = false,
    bool clearFavorite = false,
    bool clearLocked = false,
  }) {
    return NoteFilter(
      noteTypes: noteTypes ?? this.noteTypes,
      isPinned: clearPinned ? null : (isPinned ?? this.isPinned),
      isFavorite: clearFavorite ? null : (isFavorite ?? this.isFavorite),
      isLocked: clearLocked ? null : (isLocked ?? this.isLocked),
      sortOrder: sortOrder ?? this.sortOrder,
    );
  }

  bool get hasActiveFilters =>
      noteTypes.isNotEmpty ||
      isPinned != null ||
      isFavorite != null ||
      isLocked != null;

  static const NoteFilter none = NoteFilter();

  /// Returns the notes that match this filter, pinned notes first, then in
  /// the chosen sort order.
  List<Note> apply(List<Note> notes) {
    final filtered = notes.where((n) {
      if (noteTypes.isNotEmpty && !noteTypes.contains(n.type)) return false;
      if (isPinned == true && !n.isPinned) return false;
      if (isFavorite == true && !n.isFavorite) return false;
      if (isLocked == true && !n.isLocked) return false;
      return true;
    }).toList();

    filtered.sort((a, b) {
      if (a.isPinned != b.isPinned) {
        return a.isPinned ? -1 : 1;
      }
      switch (sortOrder) {
        case SortOrder.newest:
          return b.createdAt.compareTo(a.createdAt);
        case SortOrder.oldest:
          return a.createdAt.compareTo(b.createdAt);
        case SortOrder.alphabetical:
          return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      }
    });
    return filtered;
  }
}

/// Moves the note at [oldIndex] to [newIndex] within [visible], the list
/// exactly as the user sees it, and returns all notes in the new order.
///
/// Positions come from what is on screen, not from [all], because the screen
/// shows pinned notes first; using [all]'s positions would move the wrong
/// note. Notes in [all] that weren't shown keep their order at the end.
List<Note> reorderedByVisible(
  List<Note> all,
  List<Note> visible,
  int oldIndex,
  int newIndex,
) {
  if (oldIndex < 0 || oldIndex >= visible.length) return all;
  // ReorderableListView reports the slot before removal.
  if (newIndex > oldIndex) newIndex -= 1;
  newIndex = newIndex.clamp(0, visible.length - 1);

  final ordered = visible.toList();
  ordered.insert(newIndex, ordered.removeAt(oldIndex));

  final current = {for (final n in all) n.id: n};
  final seen = <String>{};
  return [
    for (final n in ordered)
      if (current.containsKey(n.id) && seen.add(n.id)) current[n.id]!,
    for (final n in all)
      if (seen.add(n.id)) n,
  ];
}

/// Once a file is uploaded the note holds its cloud link. A screen opened
/// before that still holds the phone path; keep the link so saving from that
/// screen doesn't undo the upload.
Note keepUploadedLinks(Note incoming, Note? current) {
  if (current == null) return incoming;
  String? link(String? next, String? now) =>
      next != null &&
              now != null &&
              !LocalFiles.isRemote(next) &&
              LocalFiles.isRemote(now) &&
              LocalFiles.nameOf(next) == LocalFiles.nameOf(now)
          ? now
          : next;
  return incoming.copyWith(
    voicePath: link(incoming.voicePath, current.voicePath),
    imagePath: link(incoming.imagePath, current.imagePath),
    originalImagePath:
        link(incoming.originalImagePath, current.originalImagePath),
    pdfPath: link(incoming.pdfPath, current.pdfPath),
  );
}

class NotesProvider extends ChangeNotifier {
  /// [firestore] and [deleteRemoteFile] can be replaced in tests.
  NotesProvider({
    FirebaseFirestore? firestore,
    Future<void> Function(String url)? deleteRemoteFile,
    this.versionPolicy = VersionPolicy.standard,
    NetworkMonitor? network,
  })  : _firestore = firestore,
        _deleteRemoteFile = deleteRemoteFile ?? _deleteFromStorage,
        _network = network ?? NetworkMonitor() {
    _network.addListener(notifyListeners);
  }

  /// Whether the phone can reach the internet (never proof of syncing).
  final NetworkMonitor _network;

  final FirebaseFirestore? _firestore;
  final Future<void> Function(String url) _deleteRemoteFile;
  FirebaseFirestore get _db => _firestore ?? FirebaseFirestore.instance;

  /// How many versions of a note are kept, and for how long.
  final VersionPolicy versionPolicy;

  List<Note> _notes = [];
  List<Note> _trash = []; // notes in Recently Deleted, newest deletion first
  Set<String> _pendingSyncIds = {}; // notes with changes the server hasn't got
  bool _lastSnapshotFromServer = false;

  // ── Sync status ──
  final Map<String, DateTime> _pendingSince = {}; // when changes started waiting
  final Map<String, String> _failures = {}; // noteId → why the cloud said no
  final Map<String, ({int opened, int bumps})> _chains = {}; // an editor's own saves
  DateTime? _lastSyncedAt;
  bool _syncingNow = false;
  Timer? _statusTicker;
  AppLifecycleListener? _lifecycle;

  bool _processingPurges = false;
  final Map<String, String> _lastVersionFingerprint = {};
  Map<String, List<NoteVersion>> _guestVersions = {};
  final StreamController<String> _guestVersionEvents =
      StreamController<String>.broadcast();
  List<String> _customOrder = []; // persisted drag-and-drop order (note IDs)
  bool _isDarkMode = false;
  int _themeColorIndex = 21;
  bool _notificationsEnabled = true;
  bool _appLockEnabled = false;
  bool _biometricEnabled = true;
  bool _isGridView = false;
  bool _groupByDate = false;
  bool _isLoading = true;
  bool _remindersRescheduled = false;
  bool _isGuestMode = false;
  String _searchQuery = '';
  NoteFilter _filter = NoteFilter.none;
  TimeOfDay _reminderTime = const TimeOfDay(hour: 9, minute: 0);

  // Per-user Firestore path
  String? _userId;
  CollectionReference get _notesCollection => _db
      .collection('users')
      .doc(_userId!)
      .collection('notes');

  // Stream subscription for real-time updates
  StreamSubscription<QuerySnapshot>? _notesSubscription;
  Timer? _loadingTimeout;
  AttachmentSyncService? _attachmentSync;

  List<Note> get notes => _notes;

  /// Notes in Recently Deleted, most recently deleted first.
  List<Note> get trash => _trash;
  int get trashCount => _trash.length;

  /// True while this note has a change that hasn't reached the server yet.
  bool isPendingSync(String noteId) => _pendingSyncIds.contains(noteId);
  int get pendingSyncCount => _pendingSyncIds.length;

  /// Where one note is on its way to the cloud.
  SyncStatus syncStatusOf(String noteId) {
    final hasConflict = [..._notes, ..._trash]
        .any((n) => n.id == noteId && n.hasConflict);
    final since = _pendingSince[noteId];
    return deriveSyncStatus(SyncFacts(
      isGuest: _isGuestMode,
      hasUnconfirmedChanges: _pendingSyncIds.contains(noteId),
      isOnline: _network.isOnline,
      waiting: since == null ? Duration.zero : DateTime.now().difference(since),
      failed: _failures.containsKey(noteId),
      hasConflict: hasConflict,
    ));
  }

  /// Why the cloud refused changes to this note, if it did.
  String? syncErrorOf(String noteId) => _failures[noteId];

  /// Notes that need a person's attention, conflicts first.
  List<Note> get notesNeedingAttention {
    final all = [..._notes, ..._trash];
    return [
      ...all.where((n) => n.hasConflict),
      ...all.where((n) => !n.hasConflict && _failures.containsKey(n.id)),
    ];
  }

  SyncSummary get syncSummary {
    final all = [..._notes, ..._trash];
    return SyncSummary(
      total: all.length,
      pending: _isGuestMode ? 0 : _pendingSyncIds.length,
      failed: _failures.length,
      conflicts: all.where((n) => n.hasConflict).length,
      isOnline: _network.isOnline,
      isSyncing: _syncingNow ||
          (_network.isOnline == true &&
              _pendingSince.values.any((t) =>
                  DateTime.now().difference(t) < syncStalledAfter)),
      lastSyncedAt: _lastSyncedAt,
    );
  }
  bool get isDarkMode => _isDarkMode;
  int get themeColorIndex => _themeColorIndex;
  bool get notificationsEnabled => _notificationsEnabled;
  TimeOfDay get reminderTime => _reminderTime;
  bool get appLockEnabled => _appLockEnabled;
  bool get biometricEnabled => _biometricEnabled;
  bool get isGridView => _isGridView;
  bool get groupByDate => _groupByDate;
  bool get isLoading => _isLoading;
  bool get isGuestMode => _isGuestMode;

  final Set<String> _announcedConflicts = {};

  /// Notes whose conflict the person has not been told about yet. Asking
  /// again does not return the same note twice, so a conflict that is left
  /// for later is not announced over and over.
  List<Note> takeNewConflicts() {
    final fresh = [
      for (final n in [..._notes, ..._trash])
        if (n.hasConflict && !_announcedConflicts.contains(n.id)) n,
    ];
    _announcedConflicts.addAll(fresh.map((n) => n.id));
    return fresh;
  }
  String get searchQuery => _searchQuery;
  NoteFilter get filter => _filter;
  bool get hasActiveFilters => _filter.hasActiveFilters;

  // Search notes by title, content, or OCR text
  List<Note> searchNotes(String query) {
    if (query.isEmpty) return [];
    final lowerQuery = query.toLowerCase();
    return _notes.where((note) {
      return note.title.toLowerCase().contains(lowerQuery) ||
          note.content.toLowerCase().contains(lowerQuery) ||
          (note.ocrText?.toLowerCase().contains(lowerQuery) ?? false) ||
          note.tags.any((tag) => tag.toLowerCase().contains(lowerQuery));
    }).toList();
  }

  // Search folders by name
  List<Folder> searchFolders(String query) {
    if (query.isEmpty) return [];
    final lowerQuery = query.toLowerCase();
    return Folder.defaultFolders
        .where((folder) => folder.name.toLowerCase().contains(lowerQuery))
        .toList();
  }

  // Targeted update of OCR text — avoids overwriting other fields
  Future<void> updateNoteOcrText(String noteId, String? ocrText) async {
    if (_isGuestMode) {
      final idx = _notes.indexWhere((n) => n.id == noteId);
      if (idx != -1) {
        _notes[idx] = _notes[idx].copyWith(ocrText: ocrText, clearOcrText: ocrText == null);
        notifyListeners();
        await _persistGuestNotes();
      }
      return;
    }
    _send(_notesCollection.doc(noteId).update({'ocrText': ocrText}),
        'Updating OCR text');
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  void clearSearch() {
    _searchQuery = '';
    notifyListeners();
  }

  // Filter methods
  void setFilter(NoteFilter filter) {
    _filter = filter;
    notifyListeners();
  }

  void clearFilters() {
    _filter = NoteFilter.none;
    notifyListeners();
  }

  void toggleNoteTypeFilter(NoteType type) {
    final newTypes = Set<NoteType>.from(_filter.noteTypes);
    if (newTypes.contains(type)) {
      newTypes.remove(type);
    } else {
      newTypes.add(type);
    }
    _filter = _filter.copyWith(noteTypes: newTypes);
    notifyListeners();
  }

  void setSortOrder(SortOrder order) {
    _filter = _filter.copyWith(sortOrder: order);
    notifyListeners();
  }

  void togglePinnedFilter() {
    if (_filter.isPinned == true) {
      _filter = _filter.copyWith(clearPinned: true);
    } else {
      _filter = _filter.copyWith(isPinned: true);
    }
    notifyListeners();
  }

  void toggleFavoriteFilter() {
    if (_filter.isFavorite == true) {
      _filter = _filter.copyWith(clearFavorite: true);
    } else {
      _filter = _filter.copyWith(isFavorite: true);
    }
    notifyListeners();
  }

  void toggleLockedFilter() {
    if (_filter.isLocked == true) {
      _filter = _filter.copyWith(clearLocked: true);
    } else {
      _filter = _filter.copyWith(isLocked: true);
    }
    notifyListeners();
  }

  List<Note> applyFilters(List<Note> notes) => _filter.apply(notes);

  // Get filtered notes for display
  List<Note> get filteredNotes => applyFilters(_notes);

  // Stats
  int get totalNotes => _notes.length;
  int get voiceNotes => _notes.where((n) => n.type == NoteType.voice).length;
  int get favoriteNotes => _notes.where((n) => n.isFavorite).length;
  int get pinnedNotes => _notes.where((n) => n.isPinned).length;
  int get lockedNotes => _notes.where((n) => n.isLocked).length;
  int get documentNotes => _notes.where((n) => n.type == NoteType.document).length;
  List<Note> get documentNotesList => _notes.where((n) => n.type == NoteType.document).toList();

  // Filtered notes
  List<Note> get allNotes => _notes;
  List<Note> get pinnedNotesList => _notes.where((n) => n.isPinned).toList();
  List<Note> get voiceNotesList =>
      _notes.where((n) => n.type == NoteType.voice).toList();
  List<Note> get favoriteNotesList =>
      _notes.where((n) => n.isFavorite).toList();
  List<Note> get lockedNotesList => _notes.where((n) => n.isLocked).toList();

  List<Note> getNotesByFolder(String folderId) {
    switch (folderId) {
      case 'all':
        return _notes;
      case 'voice':
        return voiceNotesList;
      case 'favorites':
        return favoriteNotesList;
      case 'locked':
        return lockedNotesList;
      default:
        return _notes.where((n) => n.folderId == folderId).toList();
    }
  }

  int getNoteCountByFolder(String folderId) {
    return getNotesByFolder(folderId).length;
  }

  // ── Custom order helpers ─────────────────────────────────────────────────

  Future<void> _loadCustomOrder() async {
    final prefs = await SharedPreferences.getInstance();
    _customOrder = prefs.getStringList('notes_custom_order') ?? [];
  }

  Future<void> _saveCustomOrder() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        'notes_custom_order', _notes.map((n) => n.id).toList());
  }

  /// Sorts [notes] in-place according to the saved custom order.
  /// Notes not yet in the saved order (e.g. newly created) appear at the end.
  void _applyCustomOrder(List<Note> notes) {
    if (_customOrder.isEmpty) return;
    final orderMap = <String, int>{
      for (var i = 0; i < _customOrder.length; i++) _customOrder[i]: i
    };
    notes.sort((a, b) {
      final aIdx = orderMap[a.id] ?? _customOrder.length;
      final bIdx = orderMap[b.id] ?? _customOrder.length;
      return aIdx.compareTo(bIdx);
    });
  }

  // ── Preferences only (call before auth so login screen uses saved theme) ──

  Future<void> loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    _isDarkMode = prefs.getBool('darkMode') ?? false;
    _themeColorIndex = prefs.getInt('themeColorIndex') ?? 21;
    _isGuestMode = prefs.getBool(_kGuestModeKey) ?? false;
    notifyListeners();
    // So a relaunching guest lands straight in MainScreen instead of
    // LoginScreen — this runs well before AuthWrapper's splash timer ends.
    if (_isGuestMode) {
      await loadGuestNotes();
    }
  }

  // ── Load notes from Firestore with real-time updates ─────────────────────

  /// Call this after the user signs in.
  Future<void> loadNotes({required String userId}) async {
    _userId = userId;
    await DeviceIdentity.id(); // writes name the device they came from
    _isLoading = true;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      _isDarkMode = prefs.getBool('darkMode') ?? false;
      _themeColorIndex = prefs.getInt('themeColorIndex') ?? 21;
      _notificationsEnabled = prefs.getBool('notifications') ?? true;
      _appLockEnabled = prefs.getBool('appLock') ?? false;
      _biometricEnabled = prefs.getBool('biometric') ?? true;
      _isGridView = prefs.getBool('gridView') ?? false;
      _groupByDate = prefs.getBool('groupByDate') ?? false;
      final reminderHour = prefs.getInt('reminderHour') ?? 9;
      final reminderMinute = prefs.getInt('reminderMinute') ?? 0;
      _reminderTime = TimeOfDay(hour: reminderHour, minute: reminderMinute);
      // Load persisted drag-and-drop order before first Firestore snapshot
      await _loadCustomOrder();
    } catch (e) {
      debugPrint('Error loading preferences: $e');
    }

    // Without a cache (fresh install) Firestore emits nothing until the server
    // answers, so never let the shimmer outlive this timeout.
    _loadingTimeout?.cancel();
    _loadingTimeout = Timer(const Duration(seconds: 10), () {
      if (_isLoading) {
        _isLoading = false;
        notifyListeners();
      }
    });

    _startAttachmentSync();
    await _loadSyncState(userId);
    _network.start();
    _lifecycle ??= AppLifecycleListener(onResume: onAppResumed);
    _statusTicker?.cancel();
    _statusTicker = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_pendingSyncIds.isNotEmpty) notifyListeners();
    });

    // Set up real-time listener for Firestore
    _notesSubscription?.cancel();
    _notesSubscription = _notesCollection
        .orderBy('createdAt', descending: true)
        .snapshots(includeMetadataChanges: true)
        .listen((snapshot) {
      _loadingTimeout?.cancel();
      final all = snapshot.docs.map((doc) {
        final data = doc.data() as Map<String, dynamic>;
        return Note.fromFirestore(data, doc.id);
      }).toList();
      _notes = [for (final n in all) if (!n.isDeleted) n];
      _trash = _sortedTrash([for (final n in all) if (n.isDeleted) n]);
      _pendingSyncIds = {
        for (final doc in snapshot.docs)
          if (doc.metadata.hasPendingWrites) doc.id,
      };
      _lastSnapshotFromServer = !snapshot.metadata.isFromCache;
      _trackSyncState(snapshot.metadata.isFromCache);
      _applyCustomOrder(_notes); // restore drag-and-drop order
      _isLoading = false;
      _attachmentSync?.syncNow();
      if (!_remindersRescheduled) {
        _remindersRescheduled = true;
        final now = DateTime.now();
        for (final note in _notes) {
          if (note.reminderDateTime != null && note.reminderDateTime!.isAfter(now)) {
            NotificationService.scheduleNoteReminder(
              noteId: note.id,
              noteTitle: note.title,
              reminderTime: note.reminderDateTime!,
            );
          }
        }
      }
      notifyListeners();
      // Only the server can say a note is really old enough to be removed.
      if (_lastSnapshotFromServer) unawaited(_afterServerSync());
    }, onError: (error) {
      debugPrint('Error loading notes from Firestore: $error');
      _loadingTimeout?.cancel();
      _isLoading = false;
      notifyListeners();
    });

    // Reschedule on every app start in case it was lost after reboot/update.
    // Not awaited: a failure here must never block the notes list.
    if (_notificationsEnabled) {
      NotificationService.scheduleDailyReminder(_reminderTime).catchError(
        (Object e) => debugPrint('Error scheduling daily reminder: $e'),
      );
    }

    notifyListeners();
  }

  // ── Guest mode — local-only notes, no Firebase account required ──────────

  /// Call this when the user taps "Continue without an account."
  Future<void> enableGuestMode() async {
    if (_isGuestMode) return;
    _isGuestMode = true;
    _stopAttachmentSync();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kGuestModeKey, true);
    await loadGuestNotes();
    notifyListeners();
  }

  /// Guest-mode analogue of [loadNotes] — reads notes from SharedPreferences
  /// instead of opening a Firestore stream.
  Future<void> loadGuestNotes() async {
    _isLoading = true;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    _isDarkMode = prefs.getBool('darkMode') ?? false;
    _themeColorIndex = prefs.getInt('themeColorIndex') ?? 21;
    _notificationsEnabled = prefs.getBool('notifications') ?? true;
    _appLockEnabled = prefs.getBool('appLock') ?? false;
    _biometricEnabled = prefs.getBool('biometric') ?? true;
    _isGridView = prefs.getBool('gridView') ?? false;
    _groupByDate = prefs.getBool('groupByDate') ?? false;
    final reminderHour = prefs.getInt('reminderHour') ?? 9;
    final reminderMinute = prefs.getInt('reminderMinute') ?? 0;
    _reminderTime = TimeOfDay(hour: reminderHour, minute: reminderMinute);
    if (_notificationsEnabled) {
      await NotificationService.scheduleDailyReminder(_reminderTime);
    }
    await _loadCustomOrder();

    final raw = prefs.getString(_kGuestNotesKey);
    final all = raw == null || raw.isEmpty
        ? <Note>[]
        : (jsonDecode(raw) as List<dynamic>)
            .map((e) => Note.fromJson(e as Map<String, dynamic>))
            .toList();
    _notes = [for (final n in all) if (!n.isDeleted) n];
    _trash = _sortedTrash([for (final n in all) if (n.isDeleted) n]);
    _loadGuestVersions(prefs);
    _applyCustomOrder(_notes);
    await purgeExpired(); // guest notes are all on this phone, so safe to do now
    _isLoading = false;

    if (!_remindersRescheduled) {
      _remindersRescheduled = true;
      final now = DateTime.now();
      for (final note in _notes) {
        if (note.reminderDateTime != null && note.reminderDateTime!.isAfter(now)) {
          NotificationService.scheduleNoteReminder(
            noteId: note.id,
            noteTitle: note.title,
            reminderTime: note.reminderDateTime!,
          );
        }
      }
    }
    notifyListeners();
  }

  Future<void> _persistGuestNotes() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _kGuestNotesKey,
        jsonEncode([..._notes, ..._trash].map((n) => n.toJson()).toList()));
  }

  void _loadGuestVersions(SharedPreferences prefs) {
    _guestVersions = {};
    final raw = prefs.getString(_kGuestVersionsKey);
    if (raw == null || raw.isEmpty) return;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    decoded.forEach((noteId, list) {
      _guestVersions[noteId] = [
        for (final v in list as List)
          NoteVersion.fromJson(Map<String, dynamic>.from(v as Map)),
      ];
    });
  }

  Future<void> _persistGuestVersions() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kGuestVersionsKey,
      jsonEncode({
        for (final e in _guestVersions.entries)
          if (e.value.isNotEmpty) e.key: e.value.map((v) => v.toJson()).toList(),
      }),
    );
  }

  List<Note> _sortedTrash(List<Note> notes) =>
      notes..sort((a, b) => b.deletedAt!.compareTo(a.deletedAt!));

  /// Call this when a guest taps "Sign In". The notes stay on the phone until
  /// [migrateGuestNotesToFirestore] has copied them into the account.
  Future<void> leaveGuestMode() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kGuestModeKey, false);
    _isGuestMode = false;
    _notes = [];
    notifyListeners();
  }

  /// Copies notes saved as a guest into the signed-in account. Their files are
  /// uploaded afterwards by the attachment sync.
  ///
  /// A backup stays on the phone until the server has every note, and comes
  /// back as guest notes if the server refuses any of them.
  Future<void> migrateGuestNotesToFirestore(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kGuestModeKey, false);
    _isGuestMode = false;
    final raw = prefs.getString(_kGuestNotesKey);
    if (raw == null || raw.isEmpty) return;
    final guestNotes = (jsonDecode(raw) as List<dynamic>)
        .map((e) => Note.fromJson(e as Map<String, dynamic>))
        .toList();

    final collection = _db.collection('users').doc(userId).collection('notes');
    final versionsRaw = prefs.getString(_kGuestVersionsKey);
    final versions = <NoteVersion>[
      if (versionsRaw != null && versionsRaw.isNotEmpty)
        for (final list
            in (jsonDecode(versionsRaw) as Map<String, dynamic>).values)
          for (final v in list as List)
            NoteVersion.fromJson(Map<String, dynamic>.from(v as Map)),
    ];
    final writes = [
      for (final note in guestNotes)
        collection.doc(note.id).set(note.toFirestoreForCreate()),
      for (final v in versions)
        collection
            .doc(v.noteId)
            .collection('versions')
            .doc(v.id)
            .set(v.toFirestore()),
    ];
    await prefs.setString(_kGuestBackupKey, raw);
    await prefs.remove(_kGuestNotesKey);
    unawaited(Future.wait(writes).then((_) async {
      await prefs.remove(_kGuestBackupKey);
      await prefs.remove(_kGuestVersionsKey);
    }).catchError((Object e) async {
      debugPrint('Error migrating guest notes: $e');
      await prefs.setString(_kGuestNotesKey, raw);
    }));
  }

  /// Call this when the user signs out — clears all in-memory state.
  Future<void> clearOnSignOut() async {
    _notesSubscription?.cancel();
    _notesSubscription = null;
    _loadingTimeout?.cancel();
    _stopAttachmentSync();
    _network.stop();
    _statusTicker?.cancel();
    _pendingSince.clear();
    _failures.clear();
    _chains.clear();
    _announcedConflicts.clear();
    _lastSyncedAt = null;
    _notes = [];
    _trash = [];
    _pendingSyncIds = {};
    _lastSnapshotFromServer = false;
    _lastVersionFingerprint.clear();
    _customOrder = [];
    _userId = null;
    _isLoading = true;
    _remindersRescheduled = false;
    _searchQuery = '';
    _filter = NoteFilter.none;
    notifyListeners();
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _statusTicker?.cancel();
    _network.removeListener(notifyListeners);
    _network.dispose();
    _guestVersionEvents.close();
    _stopAttachmentSync();
    _notesSubscription?.cancel();
    _loadingTimeout?.cancel();
    super.dispose();
  }

  Future<void> toggleGridView() async {
    _isGridView = !_isGridView;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('gridView', _isGridView);
    notifyListeners();
  }

  Future<void> toggleGroupByDate() async {
    _groupByDate = !_groupByDate;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('groupByDate', _groupByDate);
    notifyListeners();
  }

  // ── Saving ───────────────────────────────────────────────────────────────

  /// Firestore saves to the phone straight away and syncs on its own, but its
  /// Future only completes once the server confirms, which never happens
  /// offline. So writes are never awaited.
  ///
  /// When the cloud refuses a change to a note ([noteId]), the change is kept
  /// on the phone ([copy]) and the note shows as failed until it is retried.
  void _send(Future<void> write, String action, {String? noteId, Note? copy}) {
    unawaited(write.then((_) {
      // The cloud confirmed this write.
      if (noteId != null) _clearFailure(noteId);
    }).catchError((Object e) {
      debugPrint('$action failed: ${e is FirebaseException ? e.code : e.runtimeType}');
      if (noteId != null) {
        _recordFailure(noteId, e is FirebaseException ? e.code : 'unknown', copy);
      }
    }));
  }

  // ── Keeping track of what the cloud has confirmed ──────────────────────

  Future<void> _loadSyncState(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final millis = prefs.getInt('last_sync_$userId');
    _lastSyncedAt =
        millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
    final raw = prefs.getString('sync_failed_$userId');
    _failures.clear();
    if (raw != null && raw.isNotEmpty) {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      map.forEach((id, entry) => _failures[id] = (entry as Map)['error'] as String);
    }
  }

  /// Called with every snapshot of the notes: which notes still have changes
  /// the cloud hasn't confirmed, and whether the cloud itself just answered.
  void _trackSyncState(bool fromCache) {
    final now = DateTime.now();
    _pendingSince.removeWhere((id, _) => !_pendingSyncIds.contains(id));
    for (final id in _pendingSyncIds) {
      _pendingSince.putIfAbsent(id, () => now);
    }
    if (!fromCache) {
      _network.report(true); // the server answered, so we are online
      if (_pendingSyncIds.isEmpty) {
        _lastSyncedAt = now;
        final uid = _userId;
        if (uid != null) {
          unawaited(SharedPreferences.getInstance()
              .then((p) => p.setInt('last_sync_$uid', now.millisecondsSinceEpoch)));
        }
      }
    }
  }

  void _recordFailure(String noteId, String code, Note? copy) {
    _failures[noteId] = code;
    unawaited(_saveFailures(noteId, copy));
    notifyListeners();
  }

  void _clearFailure(String noteId) {
    if (_failures.remove(noteId) == null) return;
    unawaited(_saveFailures(noteId, null, remove: true));
    notifyListeners();
  }

  /// Keeps the refused change on the phone so it can never be lost.
  Future<void> _saveFailures(String noteId, Note? copy, {bool remove = false}) async {
    final uid = _userId;
    if (uid == null) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('sync_failed_$uid');
    final map = raw == null || raw.isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    if (remove) {
      map.remove(noteId);
    } else {
      map[noteId] = {
        'error': _failures[noteId] ?? 'unknown',
        if (copy != null) 'note': copy.toJson(),
        if (copy == null && map[noteId] is Map && (map[noteId] as Map)['note'] != null)
          'note': (map[noteId] as Map)['note'],
      };
    }
    await prefs.setString('sync_failed_$uid', jsonEncode(map));
  }

  /// The app came back to the foreground: check the network and nudge syncing.
  void onAppResumed() {
    if (_isGuestMode || _userId == null) return;
    unawaited(syncNow());
  }

  /// "Sync now": checks the network, retries refused changes and waits (for a
  /// while) for the cloud to confirm everything.
  Future<void> syncNow() async {
    if (_isGuestMode || _userId == null || _syncingNow) return;
    _syncingNow = true;
    notifyListeners();
    try {
      final online = await _network.check();
      if (online == true) {
        await retryFailed();
        try {
          await _db.waitForPendingWrites().timeout(const Duration(seconds: 20));
        } on TimeoutException {
          // Still waiting; the status of each note says so.
        } catch (e) {
          debugPrint('Waiting for the cloud failed: ${e.runtimeType}');
        }
        unawaited(_afterServerSync());
      }
    } finally {
      _syncingNow = false;
      notifyListeners();
    }
  }

  /// Sends again the changes the cloud refused. Nothing is dropped if it fails
  /// again; the note just stays marked as failed.
  Future<void> retryFailed() async {
    final uid = _userId;
    if (_isGuestMode || uid == null || _failures.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('sync_failed_$uid');
    if (raw == null) return;
    final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    for (final id in _failures.keys.toList()) {
      final entry = map[id];
      if (entry is! Map || entry['note'] == null) {
        _clearFailure(id);
        continue;
      }
      final copy = Note.fromJson(Map<String, dynamic>.from(entry['note'] as Map));
      final code = _failures[id];
      final exists = [..._notes, ..._trash].any((n) => n.id == id);
      if (code == 'not-found' || !exists) {
        // Removed from the cloud elsewhere, but this phone still has changes:
        // keep them by putting the note back.
        _send(_notesCollection.doc(id).set(copy.toFirestoreForCreate()),
            'Retrying note', noteId: id, copy: copy);
      } else {
        _send(
          _notesCollection.doc(id).update({
            ...copy.toFirestore(),
            ..._revisionFields([..._notes, ..._trash]
                    .where((n) => n.id == id)
                    .firstOrNull
                    ?.revision ??
                copy.revision),
          }),
          'Retrying note',
          noteId: id,
          copy: copy,
        );
      }
    }
  }

  // ── Conflicts between devices ───────────────────────────────────────────

  CollectionReference<Map<String, dynamic>> _conflictsOf(String noteId) =>
      _notesCollection.doc(noteId).collection('conflicts');

  /// The unresolved conflicts of one note, newest first. Each keeps both
  /// versions, so nothing is lost while the person decides.
  Stream<List<NoteConflict>> watchOpenConflicts(String noteId) {
    if (_isGuestMode) return Stream.value(const []);
    return _conflictsOf(noteId)
        .where('status', isEqualTo: 'open')
        .snapshots()
        .map((snapshot) {
      final list = [
        for (final doc in snapshot.docs)
          NoteConflict.fromFirestore(doc.data(), doc.id, noteId),
      ]..sort((a, b) => (b.detectedAt ?? DateTime(0))
          .compareTo(a.detectedAt ?? DateTime(0)));
      return list;
    });
  }

  /// Settles a conflict.
  ///
  /// Both versions are first kept in the note's Version History. Then the note
  /// gets a new revision with the chosen content, and the conflict is marked
  /// resolved in the same step. [othersOpen] is how many other unresolved
  /// conflicts the note has; the flag stays until they are settled too.
  ///
  /// For [ConflictResolution.merged] pass the text the person approved.
  Future<void> resolveConflict({
    required Note current,
    required NoteConflict conflict,
    required ConflictResolution resolution,
    String? mergedTitle,
    String? mergedContent,
    List<ChecklistItem>? mergedChecklist,
    int othersOpen = 0,
  }) async {
    if (_isGuestMode) return;
    final base = [..._notes, ..._trash]
            .where((n) => n.id == current.id)
            .firstOrNull
            ?.revision ??
        current.revision;

    // 1. Keep both sides recoverable, whatever is chosen.
    for (final side in [conflict.remote, conflict.local]) {
      await captureVersion(
        side.applyTo(current, keepDeleted: false),
        reason: VersionReason.conflict,
        deviceName: side.deviceName.isEmpty ? null : side.deviceName,
      );
    }

    // 2. What the note becomes.
    late final Note resolved;
    switch (resolution) {
      case ConflictResolution.keepIncoming:
        resolved = conflict.local.applyTo(current);
        break;
      case ConflictResolution.keepCurrent:
        resolved = conflict.remote.applyTo(current);
        break;
      case ConflictResolution.merged:
        resolved = current.copyWith(
          title: mergedTitle ?? current.title,
          content: mergedContent ?? current.content,
          checklistItems: mergedChecklist ?? current.checklistItems,
          clearDeleted: true, // someone edited it, so it is not deleted
        );
        break;
    }
    final fields = resolved.copyWith(updatedAt: DateTime.now()).toFirestore();

    // 3. One atomic step: the note and the conflict record together.
    final batch = _db.batch();
    batch.update(_notesCollection.doc(current.id), {
      for (final key in const ['title', 'content', 'checklistItems', 'tags', 'updatedAt'])
        key: fields[key],
      'deletedAt': resolved.deletedAt == null
          ? FieldValue.delete()
          : Timestamp.fromDate(resolved.deletedAt!),
      if (othersOpen == 0) 'hasConflict': FieldValue.delete(),
      ..._revisionFields(base),
    });
    batch.update(_conflictsOf(current.id).doc(conflict.id), {
      'status': 'resolved',
      'resolution': resolution.name,
      'resolvedAt': FieldValue.serverTimestamp(),
      'resolvedRevision': base + 1,
      'resolvedByDeviceId': DeviceIdentity.idOrEmpty,
    });
    _send(batch.commit(), 'Resolving conflict', noteId: current.id);
    _lastVersionFingerprint[current.id] = noteFingerprint(resolved);
    await _setReminder(resolved, replace: true);
  }

  // ── Revisions ────────────────────────────────────────────────────────────

  /// The revision an edit is based on: the revision the editor opened the note
  /// at, plus the saves it made itself. Not whatever other devices have done
  /// since, because the editor doesn't have those changes. That difference is
  /// exactly what a conflict is.
  int _baseFor(Note note) {
    final chain = _chains[note.id];
    return chain != null && chain.opened == note.revision
        ? note.revision + chain.bumps
        : note.revision;
  }

  Map<String, dynamic> _revisionFields(int base) => {
        'revision': FieldValue.increment(1),
        'baseRevision': base,
        'lastDeviceId': DeviceIdentity.idOrEmpty,
        'lastDeviceName': DeviceIdentity.label,
      };


  /// A reminder problem must not stop a note from being saved.
  Future<void> _setReminder(Note note, {required bool replace}) async {
    try {
      if (replace) await NotificationService.cancelNoteReminder(note.id);
      final time = note.reminderDateTime;
      if (time != null && time.isAfter(DateTime.now())) {
        await NotificationService.scheduleNoteReminder(
          noteId: note.id,
          noteTitle: note.title,
          reminderTime: time,
        );
      }
    } catch (e) {
      debugPrint('Error setting reminder: $e');
    }
  }

  Future<void> addNote(Note note) async {
    if (_isGuestMode) {
      _notes.insert(0, note);
      _applyCustomOrder(_notes);
      notifyListeners();
      await _persistGuestNotes();
    } else {
      _send(
        _notesCollection.doc(note.id).set({
          ...note.toFirestoreForCreate(),
          'lastDeviceId': DeviceIdentity.idOrEmpty,
          'lastDeviceName': DeviceIdentity.label,
        }),
        'Adding note',
        noteId: note.id,
        copy: note,
      );
    }
    await _setReminder(note, replace: false);
  }

  /// Saves changes to a note. The revision number goes up when the title,
  /// text or checklist changed. A saved change never touches whether the note
  /// is in Recently Deleted, so an old copy on another phone can't undelete it.
  Future<void> updateNote(Note note) async {
    final idx = _notes.indexWhere((n) => n.id == note.id);
    final current = idx == -1
        ? _trash.where((n) => n.id == note.id).firstOrNull
        : _notes[idx];
    final contentChanged =
        current != null && noteFingerprint(current) != noteFingerprint(note);
    if (_isGuestMode) {
      if (idx != -1) {
        _notes[idx] = note.copyWith(
          revision: current!.revision + (contentChanged ? 1 : 0),
          clearDeleted: true,
        );
        notifyListeners();
        await _persistGuestNotes();
      }
    } else {
      final latest = keepUploadedLinks(note, current);
      // While a conflict is open the server's copy is the starting point, so
      // typing on doesn't raise a new conflict with every save.
      if (current != null && current.hasConflict) {
        _chains[note.id] =
            (opened: note.revision, bumps: current.revision - note.revision);
      }
      final base = _baseFor(note);
      _send(
        _notesCollection.doc(note.id).update({
          ...latest.toFirestore(),
          if (contentChanged) ..._revisionFields(base),
        }),
        'Updating note',
        noteId: note.id,
        copy: latest,
      );
      if (contentChanged) {
        _chains[note.id] = (opened: note.revision, bumps: base + 1 - note.revision);
      }
    }
    await _setReminder(note, replace: true);
  }

  /// Moves a note to Recently Deleted. Everything about it is kept.
  Future<void> moveToTrash(String id) async {
    final idx = _notes.indexWhere((n) => n.id == id);
    if (idx == -1) return;
    final now = DateTime.now();
    if (_isGuestMode) {
      final note = _notes.removeAt(idx);
      _trash = _sortedTrash([
        ..._trash,
        note.copyWith(deletedAt: now, revision: note.revision + 1),
      ]);
      notifyListeners();
      await _persistGuestNotes();
    } else {
      _send(
        _notesCollection.doc(id).update({
          'deletedAt': Timestamp.fromDate(now),
          ..._revisionFields(_notes[idx].revision),
        }),
        'Moving note to trash',
        noteId: id,
      );
    }
    await _cancelReminder(id);
  }

  /// Same as [moveToTrash]; this is what every "delete" button calls.
  Future<void> deleteNote(String id) => moveToTrash(id);

  /// Puts a note from Recently Deleted back where it was.
  Future<void> restoreFromTrash(String id) async {
    final idx = _trash.indexWhere((n) => n.id == id);
    if (idx == -1) return;
    final restored = _trash[idx].copyWith(
      clearDeleted: true,
      revision: _isGuestMode ? _trash[idx].revision + 1 : null,
    );
    if (_isGuestMode) {
      _trash.removeAt(idx);
      _notes.insert(0, restored);
      _applyCustomOrder(_notes);
      notifyListeners();
      await _persistGuestNotes();
    } else {
      _send(
        _notesCollection.doc(id).update({
          'deletedAt': FieldValue.delete(),
          ..._revisionFields(_trash[idx].revision),
        }),
        'Restoring note',
        noteId: id,
      );
    }
    await _setReminder(restored, replace: false);
  }

  /// Removes a note in Recently Deleted for good, with its files and versions.
  Future<void> deletePermanently(String id) async {
    final matches = _trash.where((n) => n.id == id);
    if (matches.isEmpty) return;
    await _purge(matches.first);
    notifyListeners();
  }

  /// Removes everything in Recently Deleted for good.
  Future<void> emptyTrash() async {
    for (final note in List.of(_trash)) {
      await _purge(note);
    }
    notifyListeners();
  }

  /// Removes a note that was never meant to be kept, such as an empty draft.
  /// It does not go to Recently Deleted.
  Future<void> discardNote(String id) async {
    final matches = [..._notes, ..._trash].where((n) => n.id == id);
    if (matches.isEmpty) return;
    await _purge(matches.first);
    notifyListeners();
  }

  /// Removes notes that have been in Recently Deleted for 30 days. On a signed
  /// in account this waits until the server has confirmed the notes, so a note
  /// restored on another phone is never removed by a phone that is behind.
  Future<int> purgeExpired({DateTime? now}) async {
    if (!_isGuestMode && !_lastSnapshotFromServer) return 0;
    final at = now ?? DateTime.now();
    final expired = _trash.where((n) => isTrashExpired(n, at)).toList();
    for (final note in expired) {
      await _purge(note);
    }
    if (expired.isNotEmpty) notifyListeners();
    return expired.length;
  }

  Future<void> _purge(Note note) async {
    final others = [..._notes, ..._trash].where((n) => n.id != note.id);
    final files = unsharedFiles([note], others, LocalFiles.nameOf);
    _notes.removeWhere((n) => n.id == note.id);
    _trash.removeWhere((n) => n.id == note.id);
    // A note that was never edited or saved has no cloud leftovers to clear.
    final mayHaveVersions =
        note.revision > 0 || _lastVersionFingerprint.containsKey(note.id);
    _lastVersionFingerprint.remove(note.id);

    // The copies on this phone go right away.
    for (final path in files) {
      try {
        final local = LocalFiles.resolve(path);
        if (!LocalFiles.isRemote(local)) file_helper.deleteFile(local);
      } catch (e) {
        debugPrint('Could not remove a file: $e');
      }
    }
    await _cancelReminder(note.id);

    if (_isGuestMode) {
      _guestVersions.remove(note.id);
      await _persistGuestNotes();
      await _persistGuestVersions();
      if (!_guestVersionEvents.isClosed) _guestVersionEvents.add(note.id);
    } else {
      _send(_notesCollection.doc(note.id).delete(), 'Deleting note');
      // The cloud copies need internet, so they wait in a list that survives
      // restarts until they are done.
      final remote = files.where(LocalFiles.isRemote).toList();
      if (remote.isNotEmpty || mayHaveVersions) {
        await _queuePurge(note.id, remote);
      }
    }
  }

  // ── Finishing a permanent deletion once there is internet ───────────────

  String get _purgeQueueKey => 'purge_queue_$_userId';

  Future<void> _queuePurge(String noteId, Iterable<String> links) async {
    final prefs = await SharedPreferences.getInstance();
    final queue = prefs.getStringList(_purgeQueueKey) ?? [];
    queue.add(jsonEncode({'noteId': noteId, 'files': links.toList(), 'attempts': 0}));
    await prefs.setStringList(_purgeQueueKey, queue);
    unawaited(_processPurges());
  }

  /// Deletes the cloud files and old versions of notes that were deleted for
  /// good. Whatever can't be done yet (no internet) is tried again later.
  Future<void> _processPurges() async {
    final uid = _userId;
    if (_processingPurges || _isGuestMode || uid == null) return;
    _processingPurges = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _purgeQueueKey;
      for (final raw in List<String>.of(prefs.getStringList(key) ?? [])) {
        if (_userId != uid) break; // signed out or switched account meanwhile
        final entry = jsonDecode(raw) as Map<String, dynamic>;
        String? replacement;
        try {
          await _finishPurge(uid, entry['noteId'] as String,
              List<String>.from(entry['files'] as List));
        } catch (e) {
          final attempts = (entry['attempts'] as int? ?? 0) + 1;
          debugPrint('Deleting cloud copies will be retried: $e');
          if (attempts < 20) replacement = jsonEncode({...entry, 'attempts': attempts});
        }
        final queue = prefs.getStringList(key) ?? [];
        final at = queue.indexOf(raw);
        if (at != -1) {
          if (replacement == null) {
            queue.removeAt(at);
          } else {
            queue[at] = replacement;
          }
          await prefs.setStringList(key, queue);
        }
      }
    } finally {
      _processingPurges = false;
    }
  }

  Future<void> _finishPurge(String uid, String noteId, List<String> files) async {
    final versions = _db
        .collection('users')
        .doc(uid)
        .collection('notes')
        .doc(noteId)
        .collection('versions');
    // Source.server on purpose: this must fail while offline, not read a cache.
    final snapshot = await versions.get(const GetOptions(source: Source.server));
    for (var i = 0; i < snapshot.docs.length; i += 400) {
      final batch = _db.batch();
      for (final doc in snapshot.docs.skip(i).take(400)) {
        batch.delete(doc.reference);
      }
      await batch.commit();
    }
    for (final url in files) {
      await _deleteRemoteFile(url);
    }
  }

  Future<void> _afterServerSync() async {
    try {
      await purgeExpired();
      await _processPurges();
    } catch (e) {
      debugPrint('Cleanup after sync failed: $e');
    }
  }

  static Future<void> _deleteFromStorage(String url) async {
    try {
      await FirebaseStorage.instance.refFromURL(url).delete();
    } on FirebaseException catch (e) {
      // Already gone, or not ours to delete: nothing more to do.
      if (e.code != 'object-not-found' && e.code != 'unauthorized') rethrow;
    }
  }

  Future<void> _cancelReminder(String id) async {
    try {
      await NotificationService.cancelNoteReminder(id);
    } catch (e) {
      debugPrint('Error cancelling reminder: $e');
    }
  }

  // ── Version history ─────────────────────────────────────────────────────

  String get _deviceLabel {
    if (kIsWeb) return 'Web';
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        return 'iOS';
      case TargetPlatform.android:
        return 'Android';
      case TargetPlatform.macOS:
        return 'macOS';
      default:
        return 'Device';
    }
  }

  CollectionReference<Map<String, dynamic>> _versionsOf(String noteId) =>
      _notesCollection.doc(noteId).collection('versions');

  /// Saves the note's current title, text and checklist as a version.
  ///
  /// Does nothing (returns null) when it is empty or when nothing changed since
  /// the newest version, so it is safe to call as often as needed.
  Future<NoteVersion?> captureVersion(
    Note note, {
    String reason = VersionReason.periodic,
    String? deviceName,
  }) async {
    final empty = note.title.isEmpty &&
        note.content.isEmpty &&
        (note.checklistItems?.isEmpty ?? true);
    if (empty) return null;

    final fingerprint = noteFingerprint(note);
    if (_lastVersionFingerprint[note.id] == fingerprint) return null;
    final latest = await _latestVersion(note.id);
    if (latest != null && latest.fingerprint == fingerprint) {
      _lastVersionFingerprint[note.id] = fingerprint;
      return null;
    }

    final version = NoteVersion.fromNote(
      note,
      id: const Uuid().v4(),
      deviceName: deviceName ?? _deviceLabel,
      reason: reason,
    );
    _lastVersionFingerprint[note.id] = fingerprint;
    if (_isGuestMode) {
      final list = _guestVersions.putIfAbsent(note.id, () => []);
      list.insert(0, version);
      for (final old in versionsToPrune(list, DateTime.now(), versionPolicy)) {
        list.removeWhere((v) => v.id == old.id);
      }
      await _persistGuestVersions();
      if (!_guestVersionEvents.isClosed) _guestVersionEvents.add(note.id);
    } else {
      _send(_versionsOf(note.id).doc(version.id).set(version.toFirestore()),
          'Saving version');
      unawaited(_pruneVersions(note.id));
    }
    return version;
  }

  Future<NoteVersion?> _latestVersion(String noteId) async {
    if (_isGuestMode) {
      final list = _guestVersions[noteId];
      return list == null || list.isEmpty ? null : list.first;
    }
    try {
      final snapshot = await _versionsOf(noteId)
          .orderBy('createdAt', descending: true)
          .limit(1)
          .get(const GetOptions(source: Source.cache));
      if (snapshot.docs.isEmpty) return null;
      final doc = snapshot.docs.first;
      return NoteVersion.fromFirestore(doc.data(), doc.id, noteId);
    } catch (_) {
      return null; // nothing on this phone to compare with
    }
  }

  Future<void> _pruneVersions(String noteId) async {
    try {
      final snapshot = await _versionsOf(noteId).get(const GetOptions(source: Source.cache));
      final all = [
        for (final doc in snapshot.docs)
          NoteVersion.fromFirestore(doc.data(), doc.id, noteId),
      ];
      for (final old in versionsToPrune(all, DateTime.now(), versionPolicy)) {
        _send(_versionsOf(noteId).doc(old.id).delete(), 'Removing old version');
      }
    } catch (e) {
      debugPrint('Could not tidy old versions: $e');
    }
  }

  /// A note's versions, newest first. Updates as versions are added.
  Stream<List<NoteVersion>> watchVersions(String noteId) {
    if (_isGuestMode) return _watchGuestVersions(noteId);
    return _versionsOf(noteId)
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map((snapshot) => [
              for (final doc in snapshot.docs)
                NoteVersion.fromFirestore(doc.data(), doc.id, noteId),
            ]);
  }

  Stream<List<NoteVersion>> _watchGuestVersions(String noteId) {
    List<NoteVersion> current() =>
        List.unmodifiable(_guestVersions[noteId] ?? const <NoteVersion>[]);
    late final StreamController<List<NoteVersion>> controller;
    StreamSubscription<String>? changes;
    controller = StreamController<List<NoteVersion>>(
      onListen: () {
        controller.add(current());
        changes = _guestVersionEvents.stream
            .where((id) => id == noteId)
            .listen((_) => controller.add(current()));
      },
      onCancel: () => changes?.cancel(),
    );
    return controller.stream;
  }

  /// Puts an older version's title, text and checklist back.
  ///
  /// What is there now is saved as a version first, and no version is ever
  /// removed by this, so the restore itself can be undone.
  Future<Note?> restoreVersion(Note current, NoteVersion version) async {
    await captureVersion(current, reason: VersionReason.beforeRestore);
    final restored = version.applyTo(current).copyWith(updatedAt: DateTime.now());
    await updateNote(restored);
    // The restored text already exists in the history; don't save it again.
    _lastVersionFingerprint[current.id] = noteFingerprint(restored);
    final idx = _notes.indexWhere((n) => n.id == current.id);
    return idx == -1 ? restored : _notes[idx];
  }

  // ── Files ────────────────────────────────────────────────────────────────

  void _startAttachmentSync() {
    _stopAttachmentSync();
    if (kIsWeb) return;
    _attachmentSync = AttachmentSyncService(
      notes: () => _notes,
      afterSync: _afterServerSync,
      resolve: LocalFiles.resolve,
      exists: file_helper.fileExists,
      upload: (item) async {
        final bytes = await file_helper.getFileBytes(item.filePath);
        return StorageHelper.uploadToFirebase(
            bytes!, item.storagePath, item.contentType);
      },
      apply: _useUploadedLink,
      download: (url) async {
        final destination = LocalFiles.pathFor(LocalFiles.nameOf(url));
        final bytes = await StorageHelper.downloadFromFirebase(url);
        if (bytes == null) return;
        // Write elsewhere first, so a half-written file is never opened.
        await file_helper.writeFileBytes('$destination.part', bytes);
        await file_helper.renameFile('$destination.part', destination);
      },
    )..start();
  }

  void _stopAttachmentSync() {
    _attachmentSync?.stop();
    _attachmentSync = null;
  }

  /// Changes only the uploaded fields, so edits made during the upload stay.
  void _useUploadedLink(PendingUpload item, String url) {
    final idx = _notes.indexWhere((n) => n.id == item.noteId);
    if (idx == -1) return;
    final current = attachmentsOf(_notes[idx]);
    final changes = <String, dynamic>{
      for (final field in item.fields)
        if (current[field] == item.storedPath) field: url,
    };
    if (changes.isEmpty) return;
    _send(_notesCollection.doc(item.noteId).update(changes), 'Saving file link');
  }

  Future<void> togglePin(String id) async {
    final index = _notes.indexWhere((n) => n.id == id);
    if (index != -1) {
      final updatedNote = _notes[index].copyWith(isPinned: !_notes[index].isPinned);
      await updateNote(updatedNote);
    }
  }

  Future<void> toggleFavorite(String id) async {
    final index = _notes.indexWhere((n) => n.id == id);
    if (index != -1) {
      final updatedNote = _notes[index].copyWith(isFavorite: !_notes[index].isFavorite);
      await updateNote(updatedNote);
    }
  }

  Future<void> toggleLock(String id) async {
    final index = _notes.indexWhere((n) => n.id == id);
    if (index != -1) {
      final updatedNote = _notes[index].copyWith(isLocked: !_notes[index].isLocked);
      await updateNote(updatedNote);
    }
  }

  /// [visible] is the list as shown on screen (pinned notes first).
  Future<void> reorderNotes(List<Note> visible, int oldIndex, int newIndex) async {
    _notes = reorderedByVisible(_notes, visible, oldIndex, newIndex);
    _customOrder = _notes.map((n) => n.id).toList();
    notifyListeners();
    await _saveCustomOrder(); // persist so order survives screen switches & restarts
  }

  Future<void> setDarkMode(bool value) async {
    _isDarkMode = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('darkMode', value);
    notifyListeners();
  }

  Future<void> setThemeColor(int index) async {
    _themeColorIndex = index;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('themeColorIndex', index);
    notifyListeners();
  }

  Future<void> setNotifications(bool value) async {
    _notificationsEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notifications', value);
    notifyListeners();

    if (value) {
      final granted = await NotificationService.requestPermissions();
      if (granted) {
        await NotificationService.scheduleDailyReminder(_reminderTime);
        await NotificationService.showInstantNotification(
          title: 'Notifications Enabled',
          body: 'You\'ll receive a daily reminder at ${_formatTime(_reminderTime)}.',
        );
      }
    } else {
      await NotificationService.cancelAll();
    }
  }

  Future<void> setReminderTime(TimeOfDay time) async {
    _reminderTime = time;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('reminderHour', time.hour);
    await prefs.setInt('reminderMinute', time.minute);
    notifyListeners();
    if (_notificationsEnabled) {
      await NotificationService.scheduleDailyReminder(time);
    }
  }

  String _formatTime(TimeOfDay time) {
    final hour = time.hourOfPeriod == 0 ? 12 : time.hourOfPeriod;
    final minute = time.minute.toString().padLeft(2, '0');
    final period = time.period == DayPeriod.am ? 'AM' : 'PM';
    return '$hour:$minute $period';
  }

  Future<void> setAppLock(bool value) async {
    _appLockEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('appLock', value);
    notifyListeners();
  }

  Future<void> setBiometric(bool value) async {
    _biometricEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('biometric', value);
    notifyListeners();
  }

  Note createNote({
    required String title,
    String content = '',
    required NoteType type,
    String? folderId,
    String? voicePath,
    String? imagePath,
    String? pdfPath,
    List<ChecklistItem>? checklistItems,
  }) {
    final now = DateTime.now();
    return Note(
      id: const Uuid().v4(),
      title: title,
      content: content,
      type: type,
      createdAt: now,
      updatedAt: now,
      folderId: folderId,
      voicePath: voicePath,
      imagePath: imagePath,
      pdfPath: pdfPath,
      checklistItems: checklistItems,
    );
  }
}
