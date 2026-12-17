import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/formatters.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/dashboard/dashboard_page.dart';
import 'package:timezone/timezone.dart' as tz;

/// C-5.1 Dashboard redesign coverage: KPI values derived from the
/// real DAOs (today vs yesterday summaries), the Sales Overview
/// aggregation function, payment-method percentages, top-selling and
/// low-stock panels, and the empty states. Harness follows the E4
/// pattern in `error_states_test.dart` (seeded in-memory database,
/// fixed signed-in admin).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

SaleWithDetails fakeSale({
  required String id,
  required DateTime when,
  required int totalStorage,
  SaleStatus status = SaleStatus.completed,
}) {
  final ms = when.millisecondsSinceEpoch;
  return SaleWithDetails(
    sale: Sale(
      id: id,
      pharmacyId: 'ph-c51',
      invoiceNumber: 'INV-$id',
      subtotal: totalStorage,
      discount: 0,
      tax: 0,
      total: totalStorage,
      status: status,
      saleDate: ms,
      createdAt: ms,
      updatedAt: ms,
    ),
    soldBy: null,
    items: const [],
    payments: const [],
  );
}

void main() {
  const pharmacyId = 'ph-c51';
  const categoryId = 'cat-c51';

  group('salesOverviewBuckets (C-5.1 aggregation)', () {
    // A fixed Wednesday: 2026-11-18 (pharmacy tz Africa/Khartoum is
    // applied by PharmacyRuntimeConfig in the widget group below;
    // for the pure function the default location is used until a
    // config is applied, so construct days relative to `now`).
    test('last7Days pairs Mon–Sun of this week with the previous week', () {
      final now = DateTime.now();
      final nowLocal = PharmacyTime.toLocal(now);
      tz.TZDateTime at(int dayOffset, int hour) => tz.TZDateTime(
        PharmacyTime.location,
        nowLocal.year,
        nowLocal.month,
        nowLocal.day + dayOffset,
        hour,
      );
      // Monday of the current week, as a local DateTime.
      final mondayOffset = -(nowLocal.weekday - 1);
      final thisMonday = at(mondayOffset, 10);
      final lastMonday = at(mondayOffset - 7, 10);
      final sales = [
        fakeSale(id: 'a', when: thisMonday, totalStorage: 10000),
        fakeSale(id: 'b', when: lastMonday, totalStorage: 4000),
        fakeSale(
          id: 'c',
          when: thisMonday,
          totalStorage: 99900,
          status: SaleStatus.voided,
        ),
      ];
      final result = salesOverviewBuckets(
        sales,
        SalesOverviewMode.last7Days,
        now: now,
      );
      expect(result.current.length, 7);
      expect(result.previous.length, 7);
      expect(result.labels.first, 'Mon');
      expect(result.labels.last, 'Sun');
      // Monday is bucket 0 in both periods; the voided sale is
      // excluded (completed-only basis).
      expect(result.current[0], 100.0);
      expect(result.previous[0], 40.0);
      expect(result.current.fold<double>(0, (a, b) => a + b), 100.0);
    });

    test('last30Days and thisMonth bucket counts and labels', () {
      final now = DateTime.now();
      final r30 = salesOverviewBuckets(
        const [],
        SalesOverviewMode.last30Days,
        now: now,
      );
      expect(r30.current.length, 30);
      expect(r30.labels.where((l) => l.isNotEmpty).length, 6);

      final rm = salesOverviewBuckets(
        const [],
        SalesOverviewMode.thisMonth,
        now: now,
      );
      final nowLocal = PharmacyTime.toLocal(now);
      expect(rm.current.length, nowLocal.day);
      expect(rm.labels.first, '1');
    });
  });

  group('DashboardPage C-5.1', () {
    late AppDatabase db;

    tz.TZDateTime pharmacyDay(int dayOffset, int hour) {
      final nowLocal = PharmacyTime.toLocal(DateTime.now());
      return tz.TZDateTime(
        PharmacyTime.location,
        nowLocal.year,
        nowLocal.month,
        nowLocal.day + dayOffset,
        hour,
      );
    }

    Future<void> seedMedicine(
      String id,
      String name, {
      double reorderLevel = 0,
    }) async {
      await db
          .into(db.medicines)
          .insert(
            MedicinesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              categoryId: const drift.Value(categoryId),
              name: drift.Value(name),
              dosageForm: const drift.Value('Tablet'),
              baseUnit: const drift.Value('Strip'),
              sellingPrice: drift.Value(
                ScaledValueConverter.moneyToStorage(40),
              ),
              reorderLevel: drift.Value(
                ScaledValueConverter.quantityToStorage(reorderLevel),
              ),
            ),
          );
    }

    Future<void> seedBatch(
      String id,
      String medicineId, {
      required double quantity,
      required String expiryDate,
    }) async {
      await db
          .into(db.batches)
          .insert(
            BatchesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              medicineId: drift.Value(medicineId),
              batchNumber: drift.Value('B-$id'),
              expiryDate: drift.Value(expiryDate),
              purchasePrice: drift.Value(
                ScaledValueConverter.moneyToStorage(10),
              ),
              receivedQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(quantity),
              ),
              currentQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(quantity),
              ),
            ),
          );
    }

    Future<void> seedSale(
      String id, {
      required DateTime when,
      required int totalStorage,
      String invoice = '',
    }) async {
      final ms = when.millisecondsSinceEpoch;
      await db
          .into(db.sales)
          .insert(
            SalesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              soldById: const drift.Value('user-admin'),
              invoiceNumber: drift.Value(invoice.isEmpty ? 'INV-$id' : invoice),
              subtotal: drift.Value(totalStorage),
              total: drift.Value(totalStorage),
              status: const drift.Value(SaleStatus.completed),
              saleDate: drift.Value(ms),
              createdAt: drift.Value(ms),
              updatedAt: drift.Value(ms),
            ),
          );
    }

    Future<void> seedPayment(
      String id,
      String saleId, {
      required PaymentMethod method,
      required int amountStorage,
    }) async {
      await db
          .into(db.payments)
          .insert(
            PaymentsCompanion(
              id: drift.Value(id),
              saleId: drift.Value(saleId),
              paymentMethod: drift.Value(method),
              amount: drift.Value(amountStorage),
              status: const drift.Value(PaymentStatus.completed),
            ),
          );
    }

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await db
          .into(db.pharmacies)
          .insert(
            const PharmaciesCompanion(
              id: drift.Value(pharmacyId),
              name: drift.Value('C51 Pharmacy'),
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

    Future<void> pumpDashboard(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            await authOverride(),
          ],
          child: const MaterialApp(
            locale: Locale('en'),
            supportedLocales: [Locale('en'), Locale('ar')],
            localizationsDelegates: [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: DashboardPage(),
          ),
        ),
      );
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

    testWidgets('KPI cards show real values and yesterday comparisons', (
      tester,
    ) async {
      // Today: one completed sale of 200.00. Yesterday: one of
      // 100.00. No batch allocations, so COGS is 0 and the margin
      // is 100% on both days (percentage-point difference 0).
      await seedSale(
        'sale-today',
        when: pharmacyDay(0, 10),
        totalStorage: 20000,
        invoice: 'INV-TODAY-1',
      );
      await seedSale(
        'sale-yesterday',
        when: pharmacyDay(-1, 10),
        totalStorage: 10000,
      );
      await pumpDashboard(tester);

      expect(find.text("Today's Sales"), findsOneWidget);
      expect(find.text(AppFormatters.currency(200)), findsWidgets);
      expect(find.text('Total Transactions'), findsOneWidget);
      expect(find.text('Avg. Transaction'), findsOneWidget);
      // The existing 'profitMargin' key renders as 'Gross Margin'.
      expect(find.text('Gross Margin'), findsOneWidget);
      expect(find.text('100.0 %'), findsOneWidget);
      // Sales and average both doubled vs yesterday.
      expect(find.text('+100.0% from yesterday'), findsNWidgets(2));
      // Transactions (1 vs 1) and margin points (100 vs 100) are flat.
      expect(find.text('0.0% from yesterday'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    });

    testWidgets('payment doughnut legend, top selling and low stock panels', (
      tester,
    ) async {
      await seedMedicine('med-para', 'Paracetamol');
      await seedMedicine('med-amox', 'Amoxicillin', reorderLevel: 10);
      await seedBatch(
        'batch-amox',
        'med-amox',
        quantity: 3,
        expiryDate: '2027-06-01',
      );
      await seedSale(
        'sale-1',
        when: pharmacyDay(0, 9),
        totalStorage: 20000,
        invoice: 'INV-C51-1',
      );
      await seedPayment(
        'pay-1',
        'sale-1',
        method: PaymentMethod.cash,
        amountStorage: 15000,
      );
      await seedPayment(
        'pay-2',
        'sale-1',
        method: PaymentMethod.card,
        amountStorage: 5000,
      );
      await db
          .into(db.saleItems)
          .insert(
            SaleItemsCompanion(
              id: const drift.Value('item-1'),
              saleId: const drift.Value('sale-1'),
              medicineId: const drift.Value('med-para'),
              quantity: drift.Value(ScaledValueConverter.quantityToStorage(5)),
              unitPrice: drift.Value(ScaledValueConverter.moneyToStorage(40)),
              total: drift.Value(20000),
            ),
          );
      await pumpDashboard(tester);

      // Payment Methods: 150 cash / 50 card of 200 this month.
      expect(find.text('Payment Methods'), findsOneWidget);
      expect(find.text('75.0 %'), findsOneWidget);
      expect(find.text('25.0 %'), findsOneWidget);
      expect(find.text('Total Transaction This Month'), findsOneWidget);

      // Top Selling Products: Paracetamol, 5 units.
      expect(find.text('Top Selling Products'), findsOneWidget);
      expect(find.text('5 Units Sold'), findsOneWidget);

      // Low Stock Alerts: Amoxicillin with 3 left.
      expect(find.text('Low Stock Alerts'), findsOneWidget);
      expect(find.text('Amoxicillin'), findsOneWidget);
      expect(find.text('3 left'), findsOneWidget);

      // Recent Transactions: invoice + Cash as first payment method.
      expect(find.text('INV-C51-1'), findsOneWidget);
      expect(find.text('Cash'), findsWidgets);
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    });

    testWidgets('empty dashboard keeps honest empty states', (tester) async {
      await pumpDashboard(tester);

      expect(find.text("Today's Sales"), findsOneWidget);
      // Both days quiet: the comparison line is the flat 0.0% form.
      expect(find.text('0.0% from yesterday'), findsWidgets);
      // Sales Overview + Payment Methods + Top Selling show noData;
      // Recent Transactions keeps its distinct empty state.
      expect(find.text('No data available.'), findsWidgets);
      expect(find.text('No sales transactions yet.'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    });
  });
}
