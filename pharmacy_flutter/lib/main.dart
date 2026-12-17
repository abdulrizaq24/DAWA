import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/data/latest.dart' as tz_data;

import 'app/app.dart';
import 'app/window_setup.dart';
import 'providers/app_providers.dart';
import 'providers/auth_provider.dart';
import 'providers/locale_provider.dart';
import 'services/language_preference_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // IANA timezone database for pharmacy business dates (Phase B).
  tz_data.initializeTimeZones();

  await setupDesktopWindow();

  // Seed the locale with the device's last-used language so the very
  // first frame (login/setup included) renders in it — no flash of
  // English on restart (Completion Phase B). A missing or corrupt
  // preference store degrades to English and never blocks startup.
  var initialLocale = const Locale('en');
  try {
    initialLocale = await LanguagePreferenceService().loadLastUsed();
  } catch (_) {
    initialLocale = const Locale('en');
  }

  runApp(
    ProviderScope(
      overrides: [
        localeProvider.overrideWith(
          (ref) => LocaleNotifier(
            initialLocale: initialLocale,
            preferences: ref.watch(languagePreferenceServiceProvider),
            currentUserId: () =>
                ref.read(authStateProvider).currentUser?.id,
          ),
        ),
      ],
      child: const PharmacyApp(),
    ),
  );
}
