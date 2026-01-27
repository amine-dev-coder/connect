import 'package:flutter/material.dart';
import '../services/storage_service.dart';

class ThemeProvider with ChangeNotifier {
  ThemeMode _themeMode = ThemeMode.system;
  final _storage = StorageService();

  ThemeMode get themeMode => _themeMode;

  void loadTheme() {
    final modeName = _storage.getThemeMode();
    if (modeName != null) {
      _themeMode = ThemeMode.values.firstWhere(
        (e) => e.name == modeName,
        orElse: () => ThemeMode.system,
      );
      notifyListeners();
    }
  }

  void toggleTheme(bool isDark) {
    _themeMode = isDark ? ThemeMode.dark : ThemeMode.light;
    _storage.saveThemeMode(_themeMode.name);
    notifyListeners();
  }
}
