import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/language_preference_service.dart';

/// Holds the application's active locale.
///
/// Completion Phase B adds persistence: the notifier can be seeded
/// with the last-used locale at startup (see `main()`), applies a
/// signed-in user's own stored preference after login
/// ([applyForUser]), and persists every change through
/// [LanguagePreferenceService] — keyed by the current user's id when
/// signed in, otherwise as the device's last-used locale. Persistence
/// is best-effort bookkeeping: a storage failure never breaks the UI
/// or blocks a language switch.
class LocaleNotifier extends StateNotifier<Locale> {
  final LanguagePreferenceService? _preferences;
  final String? Function()? _currentUserId;

  LocaleNotifier({
    Locale initialLocale = const Locale('en'),
    LanguagePreferenceService? preferences,
    String? Function()? currentUserId,
  }) : _preferences = preferences,
       _currentUserId = currentUserId,
       super(LanguagePreferenceService.normalize(initialLocale));

  void setLocale(Locale newLocale) {
    final normalized = LanguagePreferenceService.normalize(newLocale);
    if (state.languageCode != normalized.languageCode) {
      state = normalized;
    }
    _persist(normalized);
  }

  void toggleLocale() {
    if (state.languageCode == 'en') {
      setLocale(const Locale('ar'));
    } else {
      setLocale(const Locale('en'));
    }
  }

  /// Applies [userId]'s stored preference (called after sign-in).
  /// Also refreshes the device's last-used locale, since the user's
  /// language is now the one in effect on this device.
  Future<void> applyForUser(String userId) async {
    final preferences = _preferences;
    if (preferences == null) return;
    final locale = await preferences.loadForUser(userId);
    if (state.languageCode != locale.languageCode) {
      state = locale;
    }
    await preferences.saveLastUsed(locale);
  }

  void _persist(Locale locale) {
    final preferences = _preferences;
    if (preferences == null) return;
    final userId = _currentUserId?.call();
    final Future<void> write = userId != null
        ? preferences.saveForUser(userId, locale)
        : preferences.saveLastUsed(locale);
    // Fire-and-forget: preference storage must never surface an
    // error in the UI for a language switch that already succeeded.
    write.then((_) {}, onError: (_) {});
  }

  bool get isArabic => state.languageCode == 'ar';
}

final localeProvider = StateNotifierProvider<LocaleNotifier, Locale>((ref) {
  return LocaleNotifier();
});
