import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/dashboard/dashboard_page.dart';
import 'package:pharmacy_flutter/ui/sales/sales_page.dart';

import 'package:pharmacy_flutter/ui/shell/app_shell.dart';

/// Phase E6 (finding E-10): directional chrome uses start/end
/// semantics so Arabic (RTL) mirrors the layout while English (LTR)
/// renders exactly as before. These tests inspect the real widgets:
/// the dashboard status-badge cell (AlignmentDirectional.centerStart
/// after the conversion), the AppShell sidebar border, and the POS
/// cart border (both BorderDirectional after the conversion).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-rtl';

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
            name: drift.Value('RTL Pharmacy'),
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
    await db
        .into(db.sales)
        .insert(
          SalesCompanion(
            id: const drift.Value('sale-rtl'),
            pharmacyId: const drift.Value(pharmacyId),
            soldById: const drift.Value('user-admin'),
            invoiceNumber: const drift.Value('INV-RTL-1'),
            subtotal: drift.Value(ScaledValueConverter.moneyToStorage(100)),
            total: drift.Value(ScaledValueConverter.moneyToStorage(100)),
            status: const drift.Value(SaleStatus.completed),
            saleDate: drift.Value(DateTime.now().millisecondsSinceEpoch),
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

  Widget app({required Locale locale, required List<Override> overrides, required Widget home}) {
    return ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        locale: locale,
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: home,
      ),
    );
  }

  // C-5.1: the redesigned dashboard's Recent Transactions table has
  // no status-badge cell (the reference layout has no status
  // column), so the old badge-cell assertion no longer applies to
  // this page. The dashboard RTL check now verifies the header's
  // directional start alignment: the welcome heading hugs the left
  // edge in English and the right edge in Arabic.
  testWidgets('dashboard header aligns to the directional start', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final locale in [const Locale('ar'), const Locale('en')]) {
      await tester.pumpWidget(
        app(
          locale: locale,
          overrides: [
            databaseProvider.overrideWithValue(db),
            await authOverride(),
          ],
          home: const DashboardPage(),
        ),
      );
      await settle(tester);
      final heading = find.textContaining(
        locale.languageCode == 'ar' ? 'مرحباً' : 'Welcome',
      );
      expect(heading, findsOneWidget);
      final rect = tester.getRect(heading);
      if (locale.languageCode == 'ar') {
        // Start = physical right in RTL: the heading's right edge
        // sits at the page padding (1600 - 24).
        expect(rect.right, greaterThan(1500));
      } else {
        expect(rect.left, lessThan(100));
      }
      final ambient = Directionality.of(
        tester.element(find.byType(DashboardPage)),
      );
      expect(
        ambient,
        locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
      );
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    }
  });

  testWidgets('app shell sidebar border is directional (end side)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) => const SizedBox(),
            ),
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
          locale: const Locale('ar'),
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

    final sidebarFinder = find.byWidgetPredicate((w) {
      if (w is! Container) return false;
      final decoration = w.decoration;
      return w.constraints?.maxWidth == 250 &&
          decoration is BoxDecoration &&
          decoration.border is BorderDirectional;
    });
    expect(sidebarFinder, findsOneWidget);
    final sidebar = tester.widget<Container>(sidebarFinder);
    final border =
        (sidebar.decoration as BoxDecoration).border! as BorderDirectional;
    expect(border.end, isNot(BorderSide.none));
    expect(border.start, BorderSide.none);
    // The border's dimensions resolve directionally: LTR puts the
    // divider inset on the physical right (as before E6); RTL
    // mirrors it to the physical left.
    expect(border.dimensions.resolve(TextDirection.ltr).right, 1.0);
    expect(border.dimensions.resolve(TextDirection.ltr).left, 0.0);
    expect(border.dimensions.resolve(TextDirection.rtl).left, 1.0);
    expect(border.dimensions.resolve(TextDirection.rtl).right, 0.0);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('POS cart border is directional (start side)', (tester) async {
    // Pumped in English: the fixed-width cart's content rows
    // overflow in Arabic at any viewport width (a pre-existing
    // Phase E8 item, finding F-1) — this test inspects the cart's
    // border object and resolves it in BOTH directions instead.
    tester.view.physicalSize = const Size(2400, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      app(
        locale: const Locale('en'),
        overrides: [
          databaseProvider.overrideWithValue(db),
          await authOverride(),
        ],
        home: const SalesPage(),
      ),
    );
    await settle(tester);

    final cartFinder = find.byWidgetPredicate((w) {
      if (w is! Container) return false;
      final decoration = w.decoration;
      return w.constraints?.maxWidth == 380 &&
          decoration is BoxDecoration &&
          decoration.border is BorderDirectional;
    });
    expect(cartFinder, findsOneWidget);
    final cart = tester.widget<Container>(cartFinder);
    final border =
        (cart.decoration as BoxDecoration).border! as BorderDirectional;
    expect(border.start, isNot(BorderSide.none));
    expect(border.end, BorderSide.none);
    // LTR: divider inset on the cart's physical left (as before
    // E6); RTL: mirrors to the physical right, staying between the
    // catalog and the cart.
    expect(border.dimensions.resolve(TextDirection.ltr).left, 1.0);
    expect(border.dimensions.resolve(TextDirection.ltr).right, 0.0);
    expect(border.dimensions.resolve(TextDirection.rtl).right, 1.0);
    expect(border.dimensions.resolve(TextDirection.rtl).left, 0.0);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
