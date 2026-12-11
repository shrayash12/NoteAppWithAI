import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/note.dart';
import '../models/subscription.dart';
import '../providers/notes_provider.dart';
import '../providers/usage_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/bottom_nav_bar.dart';
import '../widgets/create_note_modal.dart';
import '../widgets/photo_note_modal.dart';
import '../widgets/ai_action_dialog.dart';
import 'home_screen.dart';
import 'folders_screen.dart';
import 'voice_screen.dart';
import 'settings_screen.dart';
import 'text_note_screen.dart';
import 'drawing_screen.dart';
import 'checklist_screen.dart';
import 'document_scanner_screen.dart';
import '../widgets/smart_voice_note_modal.dart';
import '../services/shortcut_service.dart';
import '../services/widget_link_router.dart';
import '../services/widget_service.dart';
import '../utils/note_opener.dart';
import '../l10n/app_localizations.dart';
import '../widgets/animated_notification.dart';

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen>
    with SingleTickerProviderStateMixin {
  int _currentIndex = 0;
  int _previousIndex = 0;
  bool _isAnimating = false;
  bool _isForward = true;

  late final AnimationController _controller;
  late Animation<Offset> _incomingSlide;
  late Animation<Offset> _outgoingSlide;
  late final Animation<double> _incomingFade;
  late final Animation<double> _outgoingFade;

  final List<Widget> _screens = const [
    RepaintBoundary(child: HomeScreen()),
    RepaintBoundary(child: FoldersScreen()),
    RepaintBoundary(child: VoiceScreen()),
    RepaintBoundary(child: SettingsScreen()),
  ];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350),
    )..value = 1.0;

    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        if (mounted) setState(() => _isAnimating = false);
      }
    });

    _incomingSlide = _controller.drive(
      Tween<Offset>(begin: const Offset(1.0, 0), end: Offset.zero)
          .chain(CurveTween(curve: Curves.easeInOutCubic)),
    );

    _outgoingSlide = _controller.drive(
      Tween<Offset>(begin: Offset.zero, end: const Offset(-1.0, 0))
          .chain(CurveTween(curve: Curves.easeInOutCubic)),
    );

    // Fade: incoming 0→1, outgoing 1→0
    _incomingFade = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.8, curve: Curves.easeIn),
      ),
    );
    _outgoingFade = Tween<double>(begin: 1.0, end: 0.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.5, curve: Curves.easeOut),
      ),
    );

    // Attach after the first frame so a pending launcher shortcut opens on a
    // fully built screen. MainScreen only exists once the user is signed in
    // (or a guest), so login is always finished first.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ShortcutService.instance.router.attach(_handleShortcut);
      WidgetService.instance.linkRouter.attach(_handleWidgetAction);
      _notes = context.read<NotesProvider>()..addListener(_announceConflicts);
      _announceConflicts();
    });
  }

  NotesProvider? _notes;

  /// Tells the person once when a note has a conflict. A conflict that is left
  /// for later is not announced again.
  void _announceConflicts() {
    if (!mounted) return;
    final fresh = _notes?.takeNewConflicts() ?? const [];
    if (fresh.isEmpty) return;
    AnimatedNotification.show(
      context,
      type: NotificationType.error,
      customMessage: AppLocalizations.of(context).conflictFound,
    );
  }

  void _handleWidgetAction(WidgetAction action) {
    if (!mounted) return;
    switch (action) {
      case NewNoteAction():
        showTextNoteModal(context);
      case OpenNoteAction(:final noteId):
        _openNoteFromWidget(noteId);
    }
  }

  Future<void> _openNoteFromWidget(String noteId) async {
    final provider = context.read<NotesProvider>();
    if (provider.isLoading) {
      final loaded = Completer<void>();
      void onChange() {
        if (!provider.isLoading && !loaded.isCompleted) loaded.complete();
      }

      provider.addListener(onChange);
      await loaded.future
          .timeout(const Duration(seconds: 12), onTimeout: () {});
      provider.removeListener(onChange);
    }
    if (!mounted) return;

    final matches = provider.notes.where((n) => n.id == noteId);
    if (matches.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That note is no longer available.')),
      );
      return;
    }
    await openNoteWithLockCheck(context, matches.first);
  }

  void _handleShortcut(String id) {
    if (!mounted) return;
    switch (id) {
      case ShortcutRouter.newNote:
        showTextNoteModal(context);
        break;
      case ShortcutRouter.voiceNote:
        showSmartVoiceNoteModal(context);
        break;
      case ShortcutRouter.scanDocument:
        launchDocumentScanner(context);
        break;
      case ShortcutRouter.aiAssistant:
        showAIAssistantPanel(context);
        break;
    }
  }

  @override
  void dispose() {
    _notes?.removeListener(_announceConflicts);
    ShortcutService.instance.router.detach(_handleShortcut);
    WidgetService.instance.linkRouter.detach(_handleWidgetAction);
    _controller.dispose();
    super.dispose();
  }

  void _navigate(int index) {
    if (index == _currentIndex || _isAnimating) return;
    final isForward = index > _currentIndex;
    setState(() {
      _previousIndex = _currentIndex;
      _currentIndex = index;
      _isAnimating = true;
      _isForward = isForward;
    });

    // Flip directions when going backwards
    _incomingSlide = _controller.drive(
      Tween<Offset>(
        begin: Offset(isForward ? 1.0 : -1.0, 0),
        end: Offset.zero,
      ).chain(CurveTween(curve: Curves.easeInOutCubic)),
    );

    _outgoingSlide = _controller.drive(
      Tween<Offset>(
        begin: Offset.zero,
        end: Offset(isForward ? -1.0 : 1.0, 0),
      ).chain(CurveTween(curve: Curves.easeInOutCubic)),
    );

    _controller.forward(from: 0);
  }

  void _onFabPressed() {
    showCreateNoteModal(context, _onNoteTypeSelected);
  }

  void _onNoteTypeSelected(NoteType type) {
    switch (type) {
      case NoteType.text:
        showTextNoteModal(context);
        break;
      case NoteType.voice:
        _navigate(2);
        break;
      case NoteType.drawing:
        showDrawingScreen(context);
        break;
      case NoteType.photo:
        showPhotoNoteModal(context);
        break;
      case NoteType.checklist:
        showChecklistModal(context);
        break;
      case NoteType.document:
        launchDocumentScanner(context);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ClipRect(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final outgoing = _isAnimating
                ? FadeTransition(
                    opacity: _outgoingFade,
                    child: SlideTransition(
                      position: _outgoingSlide,
                      child: _screens[_previousIndex],
                    ),
                  )
                : null;
            final incoming = FadeTransition(
              opacity: _incomingFade,
              child: SlideTransition(
                position: _incomingSlide,
                child: _screens[_currentIndex],
              ),
            );
            return Stack(
              fit: StackFit.expand,
              children: _isForward
                  ? [if (outgoing != null) outgoing, incoming]
                  : [incoming, if (outgoing != null) outgoing],
            );
          },
        ),
      ),
      floatingActionButton: _AIFloatingButton(),
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      bottomNavigationBar: CustomBottomNavBar(
        currentIndex: _currentIndex,
        onTap: _navigate,
        onFabPressed: _onFabPressed,
      ),
    );
  }
}

/// Opens the AI Assistant sheet (also used by the "AI Assistant" app shortcut).
void showAIAssistantPanel(BuildContext context) =>
    _AIFloatingButtonState.showPanel(context);

class _AIFloatingButton extends StatefulWidget {
  @override
  State<_AIFloatingButton> createState() => _AIFloatingButtonState();
}

class _AIFloatingButtonState extends State<_AIFloatingButton>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);
    _pulseAnimation = Tween<double>(begin: 1.0, end: 1.08).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  static void showPanel(BuildContext context) {
    final colorIndex = context.read<NotesProvider>().themeColorIndex;
    final gradient = AppTheme.accentGradient(colorIndex);
    final usage = context.read<UsageProvider>();
    String usageLabel(AIFeature feature) {
      final u = usage.usageFor(feature);
      return u == null ? '' : '${u.remaining} of ${u.limit} left';
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        decoration: BoxDecoration(
          color: AppTheme.getCardColor(context),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppTheme.getDividerColor(context),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: gradient),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.auto_awesome, color: Colors.white, size: 22),
                ),
                const SizedBox(width: 14),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'AI Assistant',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.getTextPrimaryColor(context),
                      ),
                    ),
                    Text(
                      'Smart features for your notes',
                      style: TextStyle(
                        fontSize: 13,
                        color: AppTheme.getTextSecondaryColor(context),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 24),
            _AIFeatureTile(
              icon: Icons.auto_fix_high,
              label: 'Enhance Writing',
              description: 'Improve grammar & style',
              usageLabel: usageLabel(AIFeature.enhance),
              gradient: gradient,
              onTap: () {
                Navigator.pop(context);
                showAIActionSheet(context, AIActionType.enhance);
              },
            ),
            const SizedBox(height: 10),
            _AIFeatureTile(
              icon: Icons.summarize,
              label: 'Summarize',
              description: 'Get a quick summary',
              usageLabel: usageLabel(AIFeature.summarize),
              gradient: gradient,
              onTap: () {
                Navigator.pop(context);
                showAIActionSheet(context, AIActionType.summarize);
              },
            ),
            const SizedBox(height: 10),
            _AIFeatureTile(
              icon: Icons.translate,
              label: 'Translate',
              description: 'Translate to any language',
              usageLabel: usageLabel(AIFeature.translate),
              gradient: gradient,
              onTap: () {
                Navigator.pop(context);
                showAIActionSheet(context, AIActionType.translate);
              },
            ),
            const SizedBox(height: 10),
            _AIFeatureTile(
              icon: Icons.receipt_long,
              label: 'SmartScan',
              description: 'Capture, understand, organize',
              usageLabel: '',
              gradient: gradient,
              onTap: () {
                Navigator.pop(context);
                launchDocumentScanner(context, autoSave: true);
              },
            ),
            const SizedBox(height: 10),
            _AIFeatureTile(
              icon: Icons.mic,
              label: 'Smart Voice Note',
              description: 'Speak, transcribe, organize',
              usageLabel: '',
              gradient: gradient,
              onTap: () {
                Navigator.pop(context);
                showSmartVoiceNoteModal(context);
              },
            ),
          ],
        ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorIndex = context.watch<NotesProvider>().themeColorIndex;
    final gradient = AppTheme.accentGradient(colorIndex);

    return ScaleTransition(
      scale: _pulseAnimation,
      child: GestureDetector(
        onTap: () => showPanel(context),
        child: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: gradient,
            ),
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: gradient[0].withOpacity(0.4),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: const Icon(
            Icons.auto_awesome,
            color: Colors.white,
            size: 26,
          ),
        ),
      ),
    );
  }
}

class _AIFeatureTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String description;
  final String usageLabel;
  final List<Color> gradient;
  final VoidCallback onTap;

  const _AIFeatureTile({
    required this.icon,
    required this.label,
    required this.description,
    this.usageLabel = '',
    required this.gradient,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppTheme.getSurfaceColor(context),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: gradient),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: Colors.white, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.getTextPrimaryColor(context),
                    ),
                  ),
                  Text(
                    description,
                    style: TextStyle(
                      fontSize: 12,
                      color: AppTheme.getTextSecondaryColor(context),
                    ),
                  ),
                ],
              ),
            ),
            if (usageLabel.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(
                  usageLabel,
                  style: TextStyle(
                    fontSize: 11,
                    color: AppTheme.getTextSecondaryColor(context),
                  ),
                ),
              ),
            Icon(Icons.chevron_right, color: AppTheme.getIconColor(context)),
          ],
        ),
      ),
    );
  }
}

