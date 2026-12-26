import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'services/turso_service.dart';
import 'services/cleanup_service.dart';
import 'services/auth_service.dart';
import 'services/screen_security_service.dart';
import 'services/update_service.dart';
import 'screens/main_navigation_screen.dart';
import 'providers/theme_provider.dart';
import 'widgets/privacy_shield_overlay.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  

  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
  
  // Cập nhật đường dẫn assets/.env để máy thật có thể đọc được
  try {
    await dotenv.load(fileName: "assets/.env");
    print("✅ Load .env thành công");
  } catch (e) {
    print("❌ Lỗi load .env: $e");
    // Bạn có thể fallback hoặc thông báo lỗi ở đây
  }
  

  // Start Turso initialization in background (non-blocking)
  TursoService().initializeDatabase().then((_) {
    print('✅ Turso Database Initialized (Background)');
  }).catchError((e) {
    print('⚠️ Turso Init Error (Background): $e');
  });

  // Auto-cleanup old deleted notes (runs in background)
  CleanupService().cleanupOnAppStart();

  // Apply persisted global screenshot protection preference
  await ScreenSecurityService().initialize();

  // Resolve real installed app version & configure native desktop updater (WinSparkle)
  unawaited(UpdateService().initialize());

  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final ThemeProvider _themeProvider = ThemeProvider();
  final AuthService _authService = AuthService();

  @override
  void initState() {
    super.initState();
    // Listen to theme changes
    _themeProvider.addListener(() {
      setState(() {});
    });
    // Listen to auth changes
    _authService.addListener(() {
      setState(() {});
    });
  }

  @override
  void dispose() {
    _themeProvider.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Inkveil',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: FlutterQuillLocalizations.localizationsDelegates,
      supportedLocales: FlutterQuillLocalizations.supportedLocales,
      themeMode: _themeProvider.themeMode,
      theme: _themeProvider.buildTheme(Brightness.light),
      darkTheme: _themeProvider.buildTheme(Brightness.dark),
      builder: (context, child) => PrivacyShieldOverlay(
        child: child ?? const SizedBox.shrink(),
      ),
      home: MainNavigationScreen(themeProvider: _themeProvider),
    );
  }
}
