import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/dashboard/dashboard_page.dart';
import 'package:pharmacy_flutter/ui/shell/app_shell.dart';

/// C-10: the app shell adapts to the WINDOW width — mobile (<600)
/// gets an AppBar + navigation drawer and the full content width,
/// tablet (600–1023) gets a compact icon rail, and desktop (>=1024)
/// keeps the classic 250px sidebar. The child pages here are stubs
/// (plus one real DashboardPage) so the assertions isolate the
/// shell's own structure.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-c10';

  late AppDatabase db;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('C10 Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-admin'),
            name: drift.Value(RoleName.admin),
          ),
        );
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value('user-admin'),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-admin'),
            name: drift.Value('Admin'),
            username: drift.Value('admin'),
            passwordHash: drift.Value('hash'),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<Override> authOverride() async {
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    final user = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();
    return authStateProvider.overrideWith(
      (ref) => FixedAuthNotifier(
        ref,
        AuthState(currentUser: user, currentPharmacy: pharmacy),
      ),
    );
  }

  Finder sidebarFinder() => find.byWidgetPredicate((w) {
    if (w is! Container) return false;
    final decoration = w.decoration;
    return w.constraints?.maxWidth == 250 &&
        decoration is BoxDecoration &&
        decoration.border is BorderDirectional;
  });

  Finder railFinder() => find.byWidgetPredicate((w) {
    if (w is! Container) return false;
    final decoration = w.decoration;
    return w.constraints?.maxWidth == 72 &&
        decoration is BoxDecoration &&
        decoration.border is BorderDirectional;
  });

  Future<void> pumpShell(
    WidgetTester tester, {
    required Size size,
    Locale locale = const Locale('en'),
    Widget child = const SizedBox(),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        ShellRoute(
          builder: (context, state, routedChild) =>
              AppShell(child: routedChild),
          routes: [
            GoRoute(path: '/', builder: (context, state) => child),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          await authOverride(),
        ],
        child: MaterialApp.router(
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          routerConfig: router,
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('mobile 360x800: AppBar + drawer, no sidebar, full width', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(360, 800));

    expect(find.byType(AppBar), findsOneWidget);
    expect(sidebarFinder(), findsNothing);
    expect(railFinder(), findsNothing);
    expect(tester.takeException(), isNull);

    // Open the drawer: every destination stays reachable with its
    // label, and tapping one closes the drawer again.
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsOneWidget);
    expect(find.text('Dashboard'), findsWidgets);
    await tester.tap(find.text('Dashboard').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('mobile 412x915 AR: AppBar renders RTL without overflow', (
    tester,
  ) async {
    await pumpShell(
      tester,
      size: const Size(412, 915),
      locale: const Locale('ar'),
    );

    expect(find.byType(AppBar), findsOneWidget);
    expect(sidebarFinder(), findsNothing);
    expect(
      Directionality.of(tester.element(find.byType(AppShell))),
      TextDirection.rtl,
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('tablet 768x1024: compact rail, no AppBar, no sidebar', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(768, 1024));

    expect(railFinder(), findsOneWidget);
    expect(sidebarFinder(), findsNothing);
    expect(find.byType(AppBar), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('desktop 1280x800: classic sidebar, no AppBar or rail', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(1280, 800));

    expect(sidebarFinder(), findsOneWidget);
    expect(railFinder(), findsNothing);
    expect(find.byType(AppBar), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('dashboard page itself fits a 360x800 phone width', (
    tester,
  ) async {
    await pumpShell(
      tester,
      size: const Size(360, 800),
      child: const DashboardPage(),
    );

    expect(find.byType(DashboardPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
