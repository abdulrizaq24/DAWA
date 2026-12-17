import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'authorization_service.dart';

/// Per-user language preference storage (Completion Phase B).
///
/// Language is a PERSONAL preference, so it deliberately does NOT
/// live in the shared pharmacy profile (or anywhere in the database —
/// there is no schema for it). It is kept in the platform's
/// key-value store (`shared_preferences`), keyed per user:
///
/// - `locale.user.<userId>` — the signed-in user's own choice, and
/// - `locale.lastUsed` — the most recently applied locale, read at
///   startup so pre-login screens (login, setup) open in the last
///   language used on this device.
///
/// Only `en` and `ar` are supported (the app's `supportedLocales`);
/// any other stored or requested value normalizes to English. Reads
/// of missing/corrupt values fall back to English and never throw.
class LanguagePreferenceService {
  final AuthorizationService? _authz;
  final Future<SharedPreferences> Function() _prefsLoader;

  LanguagePreferenceService({
    AuthorizationService? authz,
    Future<SharedPreferences> Function()? prefsLoader,
  }) : _authz = authz,
       _prefsLoader = prefsLoader ?? SharedPreferences.getInstance;

  static const String _lastUsedKey = 'locale.lastUsed';
  static const List<String> supportedLanguageCodes = ['en', 'ar'];

  static String _userKey(String userId) => 'locale.user.$userId';

  static Locale normalize(Locale locale) {
    return supportedLanguageCodes.contains(locale.languageCode)
        ? Locale(locale.languageCode)
        : const Locale('en');
  }

  static Locale _decode(String? raw) {
    if (raw == null) return const Locale('en');
    return normalize(Locale(raw.trim().toLowerCase()));
  }

  /// The locale to seed the app with at startup: the last one applied
  /// on this device, or English when none/corrupt.
  Future<Locale> loadLastUsed() async {
    final prefs = await _prefsLoader();
    return _decode(prefs.getString(_lastUsedKey));
  }

  /// [userId]'s own stored locale; falls back to [loadLastUsed] when
  /// the user has never chosen one, then to English.
  Future<Locale> loadForUser(String userId) async {
    final prefs = await _prefsLoader();
    final raw = prefs.getString(_userKey(userId));
    if (raw != null) return _decode(raw);
    return _decode(prefs.getString(_lastUsedKey));
  }

  /// Records [locale] as the last one applied on this device.
  Future<void> saveLastUsed(Locale locale) async {
    final prefs = await _prefsLoader();
    await prefs.setString(_lastUsedKey, normalize(locale).languageCode);
  }

  /// Records [locale] as [userId]'s own preference (and as the
  /// device's last-used locale, since it is now in effect).
  Future<void> saveForUser(String userId, Locale locale) async {
    final prefs = await _prefsLoader();
    final code = normalize(locale).languageCode;
    await prefs.setString(_userKey(userId), code);
    await prefs.setString(_lastUsedKey, code);
  }

  /// Sets the ACTOR'S OWN language preference, with authorization:
  /// when an [AuthorizationService] is wired in, the actor must
  /// resolve to an active user (unknown/inactive actors are rejected
  /// with [AuthorizationException]) before anything is written. The
  /// write is always keyed by the actor's own id — no caller can set
  /// another user's preference through this API.
  Future<void> setOwnLanguage({
    required String actorId,
    required Locale locale,
  }) async {
    final authz = _authz;
    if (authz != null) {
      await authz.resolveActor(actorId);
    }
    await saveForUser(actorId, locale);
  }
}
