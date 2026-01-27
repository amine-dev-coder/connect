import 'package:flutter/material.dart';
import '../services/storage_service.dart';

class LocaleProvider with ChangeNotifier {
  Locale? _locale;
  final _storage = StorageService();

  Locale? get locale => _locale;

  void setLocale(Locale locale) {
    _locale = locale;
    _storage.saveLocale(locale.languageCode);
    notifyListeners();
  }

  void loadLocale() {
    final languageCode = _storage.getLocale();
    if (languageCode != null) {
      _locale = Locale(languageCode);
      notifyListeners();
    }
  }
}
