import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/report_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/dashboard/dashboard_page.dart';
import 'package:pharmacy_flutter/ui/reports/reports_page.dart';
import 'package:pharmacy_flutter/ui/sales/sales_page.dart';
import '../support/sales_pin_test_helper.dart';

/// Phase E4 widget coverage for the future-hoisting half of the fix
/// (findings A-3 / F-6): page loads live in STORED futures/streams,
/// so rebuilding a page must not refire its queries — and the POS
/// stock map is ONE query for the whole grid, not one per cell. The
/// counters below are the proof: they count real DAO invocations
/// through full page pumps.
///
/// Note on baselines: on the very first frames the auth bootstrap
/// has not delivered the pharmacy yet, so a page may run its stored
/// future once for the empty bootstrap id before the real pharmacy
/// arrives. The assertions therefore pin the count AFTER settling
/// and require rebuilds to add ZERO further calls.
void main() {
  const pharmacyId = 'ph-ui';
  const categoryId = 'cat-ui';

  late AppDatabase db;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('UI Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Widget app({required List<Override> overrides, required Widget home}) {
    return ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        locale: const Locale('en'),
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

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    required List<Override> overrides,
    required Widget home,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(overrides: overrides, home: home));
    await settle(tester);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('reports: rebuilds do not re-run the stored queries', (
    tester,
  ) async {
    final reportDao = CountingReportDao(db);
    final overrides = <Override>[
      databaseProvider.overrideWithValue(db),
      reportDaoProvider.overrideWithValue(reportDao),
    ];
    await pumpPage(tester, overrides: overrides, home: const ReportsPage());
    final afterFirstPump = reportDao.summaryCalls;
    expect(afterFirstPump, greaterThanOrEqualTo(1));
    // C-5.9: the first KPI card's label key is 'netSales'.
    expect(find.text('Net Sales'), findsOneWidget);

    // Rebuild the whole tree: the stored future is reused.
    await tester.pumpWidget(
      app(overrides: overrides, home: const ReportsPage()),
    );
    await settle(tester);

    expect(reportDao.summaryCalls, afterFirstPump);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('dashboard: rebuilds do not re-run the stored stats query', (
    tester,
  ) async {
    final reportDao = CountingReportDao(db);
    final overrides = <Override>[
      databaseProvider.overrideWithValue(db),
      reportDaoProvider.overrideWithValue(reportDao),
    ];
    await pumpPage(
      tester,
      overrides: overrides,
      home: const DashboardPage(),
    );
    final afterFirstPump = reportDao.summaryCalls;
    expect(afterFirstPump, greaterThanOrEqualTo(1));
    expect(find.text("Today's Sales"), findsOneWidget);

    await tester.pumpWidget(
      app(overrides: overrides, home: const DashboardPage()),
    );
    await settle(tester);

    expect(reportDao.summaryCalls, afterFirstPump);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets(
    'POS: one stock-map query for the grid; checkout reloads it once',
    (tester) async {
      // A signed-in pharmacist (checkout enforces Permission.posSale
      // against the seeded role) and one stocked medicine.
      await db
          .into(db.roles)
          .insert(
            const RolesCompanion(
              id: drift.Value('role-pharm'),
              name: drift.Value(RoleName.pharmacist),
            ),
          );
      await db
          .into(db.users)
          .insert(
            const UsersCompanion(
              id: drift.Value('user-pharm'),
              pharmacyId: drift.Value(pharmacyId),
              roleId: drift.Value('role-pharm'),
              name: drift.Value('Pharmacist'),
              username: drift.Value('pharmacist'),
              passwordHash: drift.Value('hash'),
            ),
          );

      // Feature D: the session user authorizes checkout with a PIN.
      await SalesPinTestHelper.setPin(db, 'user-pharm');
      await db
          .into(db.medicines)
          .insert(
            MedicinesCompanion(
              id: const drift.Value('med-pos'),
              pharmacyId: const drift.Value(pharmacyId),
              categoryId: const drift.Value(categoryId),
              name: const drift.Value('Paracetamol 500mg'),
              dosageForm: const drift.Value('Tablet'),
              baseUnit: const drift.Value('Strip'),
              sellingPrice: drift.Value(
                ScaledValueConverter.moneyToStorage(100),
              ),
              reorderLevel: drift.Value(
                ScaledValueConverter.quantityToStorage(1),
              ),
            ),
          );
      await db
          .into(db.batches)
          .insert(
            BatchesCompanion(
              id: const drift.Value('batch-pos'),
              pharmacyId: const drift.Value(pharmacyId),
              medicineId: const drift.Value('med-pos'),
              batchNumber: const drift.Value('POS-001'),
              expiryDate: drift.Value(
                PharmacyTime.expiryDatePlusDays(
                  PharmacyTime.todayExpiryString(),
                  365,
                ),
              ),
              purchasePrice: drift.Value(
                ScaledValueConverter.moneyToStorage(70),
              ),
              receivedQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(10),
              ),
              currentQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(10),
              ),
            ),
          );
      final pharmacy = await (db.select(
        db.pharmacies,
      )..where((t) => t.id.equals(pharmacyId))).getSingle();
      final user = await (db.select(
        db.users,
      )..where((t) => t.id.equals('user-pharm'))).getSingle();

      final batchDao = CountingBatchDao(db);
      final overrides = <Override>[
        databaseProvider.overrideWithValue(db),
        batchDaoProvider.overrideWithValue(batchDao),
        authStateProvider.overrideWith(
          (ref) => FixedAuthNotifier(
            ref,
            AuthState(currentUser: user, currentPharmacy: pharmacy),
          ),
        ),
      ];
      await pumpPage(tester, overrides: overrides, home: const SalesPage());

      // The whole grid (here: one stocked medicine) cost exactly ONE
      // stock-map query — the pre-E4 page ran one future PER CELL.
      // (The map loads only once medicines exist, so no bootstrap-id
      // call precedes it.)
      expect(batchDao.stockMapCalls, 1);
      expect(find.textContaining('Stock: 10'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // A full tree rebuild refires nothing.
      await tester.pumpWidget(
        app(overrides: overrides, home: const SalesPage()),
      );
      await settle(tester);
      expect(batchDao.stockMapCalls, 1);

      // Adding to the cart (a setState rebuild) refires nothing.
      await tester.tap(find.text('Paracetamol 500mg'));
      await settle(tester);
      expect(batchDao.stockMapCalls, 1);
      expect(find.text('PAY NOW'), findsOneWidget);

      // Checkout consumes stock; the page reloads the map exactly
      // once and the cell reflects the remaining 9.
      await tester.tap(find.text('PAY NOW'));
      await settle(tester);
      // Feature D: the PIN authorization dialog gates the sale.
      await tester.enterText(
        find.byKey(const Key('pinAuthorizationField')),
        SalesPinTestHelper.defaultPin,
      );
      await tester.tap(find.byKey(const Key('pinAuthorizationConfirm')));
      await settle(tester);
      expect(find.text('Transaction Successful!'), findsOneWidget);
      expect(batchDao.stockMapCalls, 2);
      await tester.tap(find.text('Close'));
      await settle(tester);
      expect(find.textContaining('Stock: 9'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    },
  );
}

/// A [ReportDao] that counts summary queries while delegating to the
/// real implementation.
class CountingReportDao extends ReportDao {
  CountingReportDao(super.db);
  int summaryCalls = 0;

  @override
  Future<SalesFinancialSummary> getFinancialSummary(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
  }) {
    summaryCalls++;
    return super.getFinancialSummary(
      pharmacyId,
      startDate: startDate,
      endDate: endDate,
    );
  }
}

/// A [BatchDao] that counts stock-map queries while delegating to
/// the real implementation.
class CountingBatchDao extends BatchDao {
  CountingBatchDao(super.db);
  int stockMapCalls = 0;

  @override
  Future<Map<String, int>> getAvailableStockByMedicine(String pharmacyId) {
    stockMapCalls++;
    return super.getAvailableStockByMedicine(pharmacyId);
  }
}

/// An [AuthNotifier] pinned to a fixed signed-in state.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}
