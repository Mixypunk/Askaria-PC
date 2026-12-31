import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';
import 'core/providers/player_provider.dart';
import 'core/providers/connect_controller_provider.dart';
import 'core/providers/downloads_provider.dart';
import 'core/services/api_service.dart';
import 'core/services/network_quality_service.dart';
import 'core/services/server_status.dart';
import 'core/services/theme_notifier.dart';
import 'core/widgets/theme_rebuilder.dart';
import 'desktop/account_recovery_screen.dart';
import 'desktop/app_desktop.dart';
import 'desktop/login_desktop.dart';
import 'core/service_locator.dart';
// ── Palette partagée (Match Web: --bg0, --bg1, --ac) ────────────────────
// Dynamique : suit ThemeNotifier (mode sombre / clair / système).
class Sp {
  Sp._();
  static bool get _dark => ThemeNotifier.instance.isDark;

  static Color get bg0 =>
      _dark ? const Color(0xFF080808) : const Color(0xFFF5F5F5);
  static Color get bg1 =>
      _dark ? const Color(0xFF111111) : const Color(0xFFFFFFFF);
  static Color get bg2 =>
      _dark ? const Color(0xFF191919) : const Color(0xFFF0F0F2);
  static Color get bg3 =>
      _dark ? const Color(0xFF222222) : const Color(0xFFE7E7EA);
  static Color get bg4 =>
      _dark ? const Color(0xFF2C2C2C) : const Color(0xFFDEDEE2);
  static Color get bg5 =>
      _dark ? const Color(0xFF383838) : const Color(0xFFD0D0D6);

  static Color get ac => const Color(0xFFE8375A); // Rouge/Rose Web
  static Color get ac2 => const Color(0xFFC92D4A); // Rouge survol (hover)
  static Color get ac4 => ac.withValues(alpha: 0.07);

  static Color get t1 =>
      _dark ? const Color(0xFFF0F0F0) : const Color(0xFF1A1A1A);
  static Color get t2 =>
      _dark ? const Color(0xFF909090) : const Color(0xFF555555);
  static Color get t3 =>
      _dark ? const Color(0xFF525252) : const Color(0xFF888888);
  static Color get t4 =>
      _dark ? const Color(0xFF303030) : const Color(0xFFB0B0B0);

  static Color get bd => _dark
      ? Colors.white.withValues(alpha: 0.07)
      : Colors.black.withValues(alpha: 0.08);
  static Color get bd2 => _dark
      ? Colors.white.withValues(alpha: 0.13)
      : Colors.black.withValues(alpha: 0.14);

  // Layout constants
  static const pagePadding = EdgeInsets.fromLTRB(28, 26, 28, 110);
  static const pagePaddingNoTop = EdgeInsets.fromLTRB(28, 0, 28, 110);
}

class GText extends StatelessWidget {
  final String t; final TextStyle? s;
  const GText(this.t, {super.key, this.s});
  @override
  Widget build(BuildContext ctx) => Text(t, style: (s ?? const TextStyle()).copyWith(color: Sp.ac));
}

class GIcon extends StatelessWidget {
  final IconData icon; final double? size;
  const GIcon(this.icon, {super.key, this.size});
  @override
  Widget build(BuildContext ctx) => Icon(icon, size: size, color: Sp.ac);
}

class GBtn extends StatelessWidget {
  final String label; final VoidCallback? onTap; final bool loading;
  const GBtn(this.label, {super.key, this.onTap, this.loading = false});
  @override
  Widget build(BuildContext ctx) => Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10), // Rayon --r du web
      child: Container(
        height: 44,
        decoration: BoxDecoration(color: Sp.ac, borderRadius: BorderRadius.circular(10)),
        alignment: Alignment.center,
        child: loading
            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
            : Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14.5)),
      ),
    ),
  );
}
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  setupServiceLocator();
  
  // Configuration de la fenêtre Desktop
  await windowManager.ensureInitialized();
  windowManager.waitUntilReadyToShow().then((_) async {
    await windowManager.setTitleBarStyle(TitleBarStyle.hidden, windowButtonVisibility: false);
    await windowManager.setSize(const Size(1000, 700));
    await windowManager.setMinimumSize(const Size(800, 600));
    await windowManager.center();
    await windowManager.show();
  });
  runApp(const _SplashWrapper());
}
class _SplashWrapper extends StatefulWidget {
  const _SplashWrapper();
  @override
  State<_SplashWrapper> createState() => _SplashWrapperState();
}
class _SplashWrapperState extends State<_SplashWrapper> {
  bool _ready = false;
  bool _logged = false;
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  bool _handlingExpiry = false;
  @override
  void initState() {
    super.initState();
    SwingApiService.sessionExpired.addListener(_onSessionExpired);
    _init();
  }
  @override
  void dispose() {
    SwingApiService.sessionExpired.removeListener(_onSessionExpired);
    super.dispose();
  }
  /// Le refresh token a été refusé : on purge la session et on revient au
  /// login, en vidant la pile pour ne pas laisser l'UI authentifiée derrière.
  Future<void> _onSessionExpired() async {
    if (_handlingExpiry) return;
    _handlingExpiry = true;
    try {
      await sl<SwingApiService>().logout();
    } catch (_) {}
    _navKey.currentState?.pushNamedAndRemoveUntil('/login', (_) => false);
    _handlingExpiry = false;
  }
  Future<void> _init() async {
    try {
      await ThemeNotifier.instance.load();
      try {
        await NetworkQualityService.instance.load();
      } catch (_) {}
      final api = sl<SwingApiService>();
      await api.loadSettings();
      ServerStatus.instance.startAutoCheck();
      _logged = await api.checkAuth();
    } catch (e) {
      debugPrint('Auth error: $e');
      _logged = sl<SwingApiService>().isLoggedIn;
    }
    if (mounted) setState(() => _ready = true);
  }
  @override
  Widget build(BuildContext context) {
    if (!_ready) return const _SplashScreen();
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: sl<PlayerProvider>()),
        ChangeNotifierProvider(create: (_) => ConnectControllerProvider()),
        ChangeNotifierProvider.value(value: ThemeNotifier.instance),
        ChangeNotifierProvider.value(value: NetworkQualityService.instance),
        ChangeNotifierProvider.value(value: ServerStatus.instance),
        ChangeNotifierProvider(create: (_) => DownloadsProvider()),
      ],
      child: _App(logged: _logged, navigatorKey: _navKey),
    );
  }
}
class _SplashScreen extends StatelessWidget {
  const _SplashScreen();
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Sp.bg0,
        body: Center(child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.music_note_rounded, size: 90, color: Sp.ac),
            const SizedBox(height: 40),
            SizedBox(width: 24, height: 24, child: CircularProgressIndicator(color: Sp.ac, strokeWidth: 2)),
          ],
        )),
      ),
    );
  }
}

ThemeData _buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final bg0 = dark ? const Color(0xFF080808) : const Color(0xFFF5F5F5);
  final bg1 = dark ? const Color(0xFF111111) : const Color(0xFFFFFFFF);
  final t1 = dark ? const Color(0xFFF0F0F0) : const Color(0xFF1A1A1A);
  final t2 = dark ? const Color(0xFF909090) : const Color(0xFF555555);
  const ac = Color(0xFFE8375A);
  const ac2 = Color(0xFFC92D4A);
  return ThemeData(
    useMaterial3: false,
    fontFamily: 'Segoe UI', // Rapproche visuellement DM Sans sur Windows natif
    brightness: brightness,
    scaffoldBackgroundColor: bg0,
    colorScheme: dark
        ? ColorScheme.dark(primary: ac, secondary: ac2, surface: bg1)
        : ColorScheme.light(primary: ac, secondary: ac2, surface: bg1),
    textTheme: TextTheme(
      bodyLarge: TextStyle(color: t1),
      bodyMedium: TextStyle(color: t2),
    ),
    splashColor: ac.withValues(alpha: 0.10),
    highlightColor: ac.withValues(alpha: 0.05),
  );
}

class _App extends StatelessWidget {
  final bool logged;
  final GlobalKey<NavigatorState>? navigatorKey;
  const _App({required this.logged, this.navigatorKey});
  
  @override
  Widget build(BuildContext ctx) => Consumer<ThemeNotifier>(
    builder: (ctx, theme, _) => MaterialApp(
      navigatorKey: navigatorKey,
      title: 'Askaria',
      debugShowCheckedModeBanner: false,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      themeMode: theme.mode,
      builder: (context, child) => ThemeRebuilder(
        child: child ?? const SizedBox.shrink(),
      ),
      initialRoute: logged ? '/app' : '/login',
      routes: {
        '/login': (_) => const LoginDesktop(),
        '/recover': (_) => const AccountRecoveryScreen(),
        '/app':   (_) => const AppDesktop(),
      },
    ),
  );
}