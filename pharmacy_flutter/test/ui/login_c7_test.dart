import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/app/theme.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/login/login_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// C-9: the DAWA login page with the supplied brand artwork.
///
/// The wide layout pairs the brand artwork panel (the gradient,
/// logo, wordmark, subtitle, icon tagline and pharmacy photo scene
/// are all baked into `assets/branding/login_brand.png`, shown under
/// the curved trailing edge) with a white sign-in card on a pale
/// blue-grey panel; narrow windows show the artwork as a top band
/// over the same card. Authentication behaviour is untouched and is
/// covered elsewhere; the auth notifier is pinned to a logged-out,
/// no-pharmacy state so the page renders standalone.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpLogin(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
    Size size = const Size(1280, 1000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authStateProvider.overrideWith(
            (ref) => FixedAuthNotifier(ref, const AuthState()),
          ),
        ],
        child: MaterialApp(
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.lightTheme,
          home: const LoginPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  /// The supplied brand artwork image (presence in the tree only —
  /// widget tests do not assert decoded pixels).
  Finder brandArtwork() => find.byWidgetPredicate(
    (widget) =>
        widget is Image &&
        widget.image is AssetImage &&
        (widget.image as AssetImage).assetName ==
            'assets/branding/login_brand.png',
  );

  testWidgets('EN wide: artwork panel and sign-in card render at 1200x800', (
    tester,
  ) async {
    await pumpLogin(tester, size: const Size(1200, 800));

    // Left panel: the brand artwork fills it (wordmark, subtitle,
    // tagline and photo scene are baked into the image).
    expect(brandArtwork(), findsOneWidget);
    // Right panel card: heading and supporting message.
    expect(find.text('Welcome to DAWA'), findsOneWidget);
    expect(find.text('Sign in to access your pharmacy'), findsOneWidget);
    // Creator credit inside the card, below the button.
    expect(find.text('Designed & Developed By'), findsOneWidget);
    expect(find.text('Ahmed Fathi Suliman Elfaki'), findsOneWidget);
    expect(find.text('Creator of DAWA'), findsOneWidget);
    // The form itself is intact: storefront mark, field icons and
    // the gradient LOGIN button.
    expect(find.text('LOGIN'), findsOneWidget);
    expect(find.byIcon(Icons.person_outline), findsOneWidget);
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    // No pharmacy is configured in this state, so the only
    // storefront icon is the card header mark (no tenant line), and
    // no legacy brand string appears anywhere.
    expect(find.byIcon(Icons.storefront_outlined), findsOneWidget);
    expect(find.text('PharmaCare'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('forgot password opens the admin-reset help dialog', (
    tester,
  ) async {
    await pumpLogin(tester, size: const Size(1200, 800));

    expect(find.text('Forgot password?'), findsOneWidget);
    await tester.tap(find.text('Forgot password?'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Ask your administrator to reset your password from the Users screen.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Ask your administrator to reset your password from the Users screen.',
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('password visibility toggle flips obscureText', (tester) async {
    await pumpLogin(tester);

    final passwordFormField = find.byType(TextFormField).at(1);
    await tester.enterText(passwordFormField, 'secret');
    await tester.pump();

    TextField innerField() => tester.widget(
      find.descendant(of: passwordFormField, matching: find.byType(TextField)),
    );

    expect(innerField().obscureText, isTrue);
    expect(find.byIcon(Icons.visibility_outlined), findsOneWidget);

    await tester.tap(find.byIcon(Icons.visibility_outlined));
    await tester.pump();

    expect(innerField().obscureText, isFalse);
    expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);

    await tester.tap(find.byIcon(Icons.visibility_off_outlined));
    await tester.pump();

    expect(innerField().obscureText, isTrue);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('AR narrow: localized heading and credit render at 640x800 RTL', (
    tester,
  ) async {
    await pumpLogin(
      tester,
      locale: const Locale('ar'),
      size: const Size(640, 800),
    );

    // The brand artwork band carries the wordmark as image content.
    expect(brandArtwork(), findsOneWidget);
    expect(find.text('مرحباً بك في DAWA'), findsOneWidget);
    expect(find.text('سجّل الدخول للوصول إلى صيدليتك'), findsOneWidget);
    expect(find.text('صُمم وطُوّر بواسطة'), findsOneWidget);
    expect(find.text('Ahmed Fathi Suliman Elfaki'), findsOneWidget);
    expect(find.text('مبتكر DAWA'), findsOneWidget);
    expect(find.text('تسجيل الدخول'), findsOneWidget);
    expect(find.text('نسيت كلمة المرور؟'), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.byType(LoginPage))),
      TextDirection.rtl,
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('EN narrow: renders without overflow at 700x600', (tester) async {
    await pumpLogin(tester, size: const Size(700, 600));

    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(brandArtwork(), findsOneWidget);
    expect(find.text('Welcome to DAWA'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
