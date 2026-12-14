import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'firebase_options.dart';
import 'backup/backup_controller.dart';
import 'l10n/app_localizations.dart';
import 'models/note.dart';
import 'providers/notes_provider.dart';
import 'providers/locale_provider.dart';
import 'providers/usage_provider.dart';
import 'screens/auth_wrapper.dart';
import 'screens/main_screen.dart';
import 'services/app_lock.dart';
import 'services/shortcut_service.dart';
import 'services/widget_service.dart';
import 'services/subscription_service.dart';
import 'theme/app_theme.dart';
import 'utils/note_opener.dart';
import 'utils/notification_service.dart';
import 'utils/local_files.dart';
import 'widgets/app_lock_gate.dart';
import 'widgets/shimmer_widgets.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  // Offline first: keep every note on the phone, however many there are, and
  // give up on a file transfer quickly so it is retried later.
  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
    cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
  );
  FirebaseStorage.instance
    ..setMaxUploadRetryTime(const Duration(seconds: 30))
    ..setMaxDownloadRetryTime(const Duration(seconds: 30))
    ..setMaxOperationRetryTime(const Duration(seconds: 30));
  await LocalFiles.init();

  // Before runApp, so no note is drawn before the lock screen, and so the
  // lock hears the back button before the app's pages do.
  await AppLock.instance.load();
  WidgetsBinding.instance.addObserver(AppLock.instance);

  await GoogleSignIn.instance.initialize(
    serverClientId:
        '186920755881-n58ca34cch9f2rfd280j8mtfqb1ts22d.apps.googleusercontent.com',
  );
  GoogleSignIn.instance.authenticationEvents.listen((event) async {
    if (event is GoogleSignInAuthenticationEventSignIn) {
      final idToken = event.user.authentication.idToken;
      if (idToken != null && FirebaseAuth.instance.currentUser == null) {
        final credential = GoogleAuthProvider.credential(idToken: idToken);
        await FirebaseAuth.instance.signInWithCredential(credential);
      }
    }
  });

  await NotificationService.initialize();
  await SubscriptionService.configure();
  await ShortcutService.instance.initialize();
  await WidgetService.instance.initialize();

  NotificationService.noteTapStream.listen((noteId) async {
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return;
    final provider = ctx.read<NotesProvider>();
    final note = provider.notes.cast<Note?>().firstWhere(
      (n) => n?.id == noteId,
      orElse: () => null,
    );
    if (note != null) _openNoteFromNotification(ctx, note);
  });

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ),
  );

  runApp(const SmartNotesApp());
}

void _openNoteFromNotification(BuildContext context, Note note) {
  openNoteWithLockCheck(context, note);
}

class SmartNotesApp extends StatelessWidget {
  const SmartNotesApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (_) {
            final provider = NotesProvider()..loadPreferences();
            WidgetService.instance.attach(provider);
            return provider;
          },
        ),
        ChangeNotifierProvider(create: (_) => LocaleProvider()),
        ChangeNotifierProvider(create: (_) => UsageProvider()),
        ChangeNotifierProvider(create: (_) => BackupController()),
      ],
      child: Consumer2<NotesProvider, LocaleProvider>(
        builder: (context, notesProvider, localeProvider, child) {
          return MaterialApp(
            title: 'SmartNotes',
            debugShowCheckedModeBanner: false,
            navigatorKey: navigatorKey,
            theme: AppTheme.lightTheme(AppTheme.accentColor(notesProvider.themeColorIndex)),
            darkTheme: AppTheme.darkTheme(AppTheme.accentColor(notesProvider.themeColorIndex)),
            themeMode:
                notesProvider.isDarkMode ? ThemeMode.dark : ThemeMode.light,
            locale: localeProvider.locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            builder: (context, child) => AppLockGate(
              lock: AppLock.instance,
              actions: AppLockActions(navigatorKey),
              child: child!,
            ),
            home: const AuthWrapper(),
          );
        },
      ),
    );
  }
}
