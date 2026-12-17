import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/localization/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/locale_provider.dart';
import 'router.dart';
import 'theme.dart';

class PharmacyApp extends ConsumerWidget {
  const PharmacyApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final locale = ref.watch(localeProvider);

    // Completion Phase B: when a user signs in (or completes setup),
    // apply THEIR stored language preference. Only fires on the
    // signed-out -> signed-in transition, and applying a locale never
    // changes auth state, so this cannot loop.
    ref.listen<AuthState>(authStateProvider, (previous, next) {
      final userId = next.currentUser?.id;
      if (userId != null && previous?.currentUser?.id != userId) {
        ref.read(localeProvider.notifier).applyForUser(userId);
      }
    });

    return MaterialApp.router(
      title: 'DAWA',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('ar')],
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      routerConfig: router,
    );
  }
}
