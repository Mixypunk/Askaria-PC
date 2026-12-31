import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ThemeNotifier extends ChangeNotifier with WidgetsBindingObserver {
  static ThemeNotifier? _instance;
  static ThemeNotifier get instance => _instance ??= ThemeNotifier._();
  ThemeNotifier._() {
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
  }

  ThemeMode _mode = ThemeMode.dark;
  ThemeMode get mode => _mode;
  bool get isDark =>
      _mode == ThemeMode.dark ||
      (_mode == ThemeMode.system &&
          WidgetsBinding.instance.platformDispatcher.platformBrightness ==
              Brightness.dark);

  /// Bascule le thème en direct quand le système passe de clair à sombre (ou
  /// l'inverse) alors que le mode « système » est sélectionné.
  @override
  void didChangePlatformBrightness() {
    if (_mode == ThemeMode.system) notifyListeners();
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString('theme_mode') ?? 'dark';
      _mode = saved == 'light'
          ? ThemeMode.light
          : saved == 'system'
              ? ThemeMode.system
              : ThemeMode.dark;
    } catch (_) {}
    notifyListeners();
  }

  Future<void> setMode(ThemeMode mode) async {
    if (_mode == mode) return;
    _mode = mode;
    // Appliquer le thème dès le choix, sans attendre l'écriture des
    // préférences.
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          'theme_mode',
          mode == ThemeMode.light
              ? 'light'
              : mode == ThemeMode.system
                  ? 'system'
                  : 'dark');
    } catch (_) {}
  }
}
