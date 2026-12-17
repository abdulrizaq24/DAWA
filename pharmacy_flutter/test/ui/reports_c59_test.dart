import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/formatters.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/storage_values.dart';
import 'package:pharmacy_flutter/data/daos/purchase_dao.dart';
import 'package:pharmacy_flutter/data/daos/report_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/reports/reports_page.dart';
import 'package:timezone/timezone.dart' as tz;

/// C-5.9 widget + function coverage for the Reports & Analytics
/// redesign: every figure on the new dashboard composition is
/// asserted against a real in-memory database seeded so the exact
/// financials are known by construction.
///
/// Seed design (pharmacy Africa/Khartoum, default 30-day filter):
/// * Sale A (today): Amoxicillin ×10 @100 = 1000, allocated from a
///   batch costing 40 → COGS 400. Paid cash 600 + card 400.
/// * Sale C (10 days ago): Panadol ×6 @50 = 300, batch cost 20 →
///   COGS 120. Paid cash 300.
/// * Sale B (45 days ago — previous period only): Amoxicillin ×5
///   @100 = 500, COGS 200.
/// Current period: net sales 1300, COGS 520, profit 780, margin 60%.
/// Previous period: 500 / 200 / 300 / 60% → all comparisons +160.0%,
/// margin +0.0 pp. Payments: cash 900 (2 rows, 69.2%), card 400
/// (1 row, 30.8%), Σ = 1300 = net sales.
/// Purchases: PO of 700 dated 10 days ago, PO of 250 dated today.
/// Stock snapshot: batches of 100 healthy / 50 expiring soon /
/// 30 expired (purchase price 10 → expired value 300); Panadol's
/// usable 50 ≤ reorder 60 → the one low-stock row.
void main() {
  const pharmacyId = 'ph-c59';
  const userId = 'user-c59';

  late AppDatabase db;
  late Directory docsDir;
  late Pharmacy pharmacy;
  late User user;

  int msAgo(int days) =>
      DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;

  Future<void> seedSale(
    String id,
    String invoice, {
    required int whenMs,
    required String medicineId,
    required double qty,
    required double unitPrice,
    required String batchId,
    required List<(PaymentMethod, double)> payments,
  }) async {
    final total = qty * unitPrice;
    await db
        .into(db.sales)
        .insert(
          SalesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            soldById: const drift.Value(userId),
            invoiceNumber: drift.Value(invoice),
            subtotal: drift.Value(
              ScaledValueConverter.moneyToStorage(total),
            ),
            total: drift.Value(ScaledValueConverter.moneyToStorage(total)),
            status: const drift.Value(SaleStatus.completed),
            saleDate: drift.Value(whenMs),
            createdAt: drift.Value(whenMs),
            updatedAt: drift.Value(whenMs),
          ),
        );
    await db
        .into(db.saleItems)
        .insert(
          SaleItemsCompanion(
            id: drift.Value('item-$id'),
            saleId: drift.Value(id),
            medicineId: drift.Value(medicineId),
            quantity: drift.Value(
              ScaledValueConverter.quantityToStorage(qty),
            ),
            unitPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(unitPrice),
            ),
            total: drift.Value(ScaledValueConverter.moneyToStorage(total)),
          ),
        );
    await db
        .into(db.saleItemBatches)
        .insert(
          SaleItemBatchesCompanion(
            id: drift.Value('alloc-$id'),
            saleItemId: drift.Value('item-$id'),
            batchId: drift.Value(batchId),
            quantity: drift.Value(
              ScaledValueConverter.quantityToStorage(qty),
            ),
          ),
        );
    var i = 0;
    for (final (method, amount) in payments) {
      await db
          .into(db.payments)
          .insert(
            PaymentsCompanion(
              id: drift.Value('pay-$id-${i++}'),
              saleId: drift.Value(id),
              paymentMethod: drift.Value(method),
              amount: drift.Value(
                ScaledValueConverter.moneyToStorage(amount),
              ),
              status: const drift.Value(PaymentStatus.completed),
              paidAt: drift.Value(whenMs),
              createdAt: drift.Value(whenMs),
            ),
          );
    }
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    docsDir = await Directory.systemTemp.createTemp('c59-docs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async {
            if (call.method == 'getApplicationDocumentsDirectory') {
              return docsDir.path;
            }
            return null;
          },
        );

    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('C59 Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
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
            id: drift.Value(userId),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-admin'),
            name: drift.Value('Cashier One'),
            username: drift.Value('cashier'),
            passwordHash: drift.Value('hash'),
          ),
        );
    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value('cat-c59'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );
    await db
        .into(db.suppliers)
        .insert(
          const SuppliersCompanion(
            id: drift.Value('sup-c59'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('Supplier One'),
          ),
        );
    pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    user = await (db.select(
      db.users,
    )..where((t) => t.id.equals(userId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);

    Future<void> seedMedicine(
      String id,
      String name,
      double reorder,
    ) async {
      await db
          .into(db.medicines)
          .insert(
            MedicinesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              categoryId: const drift.Value('cat-c59'),
              name: drift.Value(name),
              dosageForm: const drift.Value('Tablet'),
              baseUnit: const drift.Value('Strip'),
              sellingPrice: drift.Value(
                ScaledValueConverter.moneyToStorage(100),
              ),
              reorderLevel: drift.Value(
                ScaledValueConverter.quantityToStorage(reorder),
              ),
            ),
          );
    }

    await seedMedicine('med1', 'Amoxicillin', 10);
    await seedMedicine('med2', 'Panadol', 60);

    Future<void> seedBatch(
      String id,
      String medicineId,
      String number,
      int expiryOffsetDays,
      double purchasePrice,
      double qty,
    ) async {
      await db
          .into(db.batches)
          .insert(
            BatchesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              medicineId: drift.Value(medicineId),
              batchNumber: drift.Value(number),
              expiryDate: drift.Value(
                PharmacyTime.expiryDatePlusDays(
                  PharmacyTime.todayExpiryString(),
                  expiryOffsetDays,
                ),
              ),
              purchasePrice: drift.Value(
                ScaledValueConverter.moneyToStorage(purchasePrice),
              ),
              receivedQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(qty),
              ),
              currentQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(qty),
              ),
            ),
          );
    }

    await seedBatch('b1', 'med1', 'B-2026-01', 365, 40, 100);
    await seedBatch('b2', 'med2', 'B-2026-02', 30, 20, 50);
    await seedBatch('b3', 'med1', 'B-2026-03', -5, 10, 30);

    await seedSale(
      'sa',
      'INV-A1',
      whenMs: msAgo(0),
      medicineId: 'med1',
      qty: 10,
      unitPrice: 100,
      batchId: 'b1',
      payments: const [(PaymentMethod.cash, 600), (PaymentMethod.card, 400)],
    );
    await seedSale(
      'sc',
      'INV-C1',
      whenMs: msAgo(10),
      medicineId: 'med2',
      qty: 6,
      unitPrice: 50,
      batchId: 'b2',
      payments: const [(PaymentMethod.cash, 300)],
    );
    await seedSale(
      'sb',
      'INV-B1',
      whenMs: msAgo(45),
      medicineId: 'med1',
      qty: 5,
      unitPrice: 100,
      batchId: 'b1',
      payments: const [(PaymentMethod.cash, 500)],
    );

    Future<void> seedPurchase(
      String id,
      String number,
      int whenMs,
      double total,
    ) async {
      await db
          .into(db.purchases)
          .insert(
            PurchasesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              supplierId: const drift.Value('sup-c59'),
              purchaseNumber: drift.Value(number),
              status: const drift.Value(PurchaseStatus.received),
              purchaseDate: drift.Value(whenMs),
              totalAmount: drift.Value(
                ScaledValueConverter.moneyToStorage(total),
              ),
              createdAt: drift.Value(whenMs),
              updatedAt: drift.Value(whenMs),
            ),
          );
    }

    await seedPurchase('po1', 'PO-001', msAgo(10), 700);
    await seedPurchase('po2', 'PO-002', msAgo(0), 250);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    PharmacyRuntimeConfig.reset();
    await db.close();
    await docsDir.delete(recursive: true);
  });

  Widget app({Locale locale = const Locale('en')}) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        authStateProvider.overrideWith(
          (ref) => FixedAuthNotifier(
            ref,
            AuthState(currentUser: user, currentPharmacy: pharmacy),
          ),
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
        home: const ReportsPage(),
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
    Locale locale = const Locale('en'),
    Size size = const Size(1400, 1000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(locale: locale));
    await settle(tester);
  }

  group('reportTrendBuckets (pure bucketing)', () {
    test('two-day range buckets daily with exact pharmacy bounds', () {
      final buckets = reportTrendBuckets(
        rangeStart: DateTime.utc(2026, 1, 31, 12),
        rangeEnd: DateTime.utc(2026, 2, 1, 12),
      );
      expect(buckets, hasLength(2));
      expect(buckets[0].label, '31 Jan');
      expect(buckets[1].label, '1 Feb');
      final khartoum = tz.getLocation('Africa/Khartoum');
      expect(
        buckets[0].startMs,
        tz.TZDateTime(khartoum, 2026, 1, 31).millisecondsSinceEpoch,
      );
      expect(
        buckets[1].endMs,
        tz.TZDateTime(khartoum, 2026, 2, 2).millisecondsSinceEpoch - 1,
      );
    });

    test('30-day range buckets into five 7-day weeks', () {
      final range = PharmacyTime.daysRangeMs(30);
      final buckets = reportTrendBuckets(
        rangeStart: DateTime.fromMillisecondsSinceEpoch(range.startMs),
        rangeEnd: DateTime.fromMillisecondsSinceEpoch(range.endMs - 1),
      );
      expect(buckets, hasLength(5));
      expect(buckets.first.label, contains('–'));
      // Buckets tile the range exactly: contiguous, no gaps.
      for (var i = 1; i < buckets.length; i++) {
        expect(buckets[i].startMs, buckets[i - 1].endMs + 1);
      }
      expect(buckets.first.startMs, range.startMs);
      expect(buckets.last.endMs, range.endMs - 1);
    });

    test('100-day range buckets by calendar month', () {
      final buckets = reportTrendBuckets(
        rangeStart: DateTime.utc(2026, 1, 1, 12),
        rangeEnd: DateTime.utc(2026, 4, 10, 12),
      );
      expect(
        buckets.map((b) => b.label),
        ['Jan 2026', 'Feb 2026', 'Mar 2026', 'Apr 2026'],
      );
    });

    test('all-time buckets as the last 12 calendar months', () {
      final buckets = reportTrendBuckets(rangeStart: null, rangeEnd: null);
      expect(buckets, hasLength(12));
      final nowLocal = PharmacyTime.toLocal(DateTime.now());
      expect(
        buckets.last.label,
        '${_monthAbbr(nowLocal.month)} ${nowLocal.year}',
      );
    });
  });

  test('loadReportTrend: exact per-bucket revenue, profit, purchases',
      () async {
    final range = PharmacyTime.daysRangeMs(30);
    final points = await loadReportTrend(
      reportDao: ReportDao(db),
      purchaseDao: PurchaseDao(db),
      pharmacyId: pharmacyId,
      rangeStart: DateTime.fromMillisecondsSinceEpoch(range.startMs),
      rangeEnd: DateTime.fromMillisecondsSinceEpoch(range.endMs - 1),
    );
    expect(points, hasLength(5));
    // 10 days ago lands in the middle weekly bucket (offsets 14-20).
    expect(points[2].revenue, 300);
    expect(points[2].profit, 180);
    expect(points[2].purchases, 700);
    // Today lands in the last bucket.
    expect(points[4].revenue, 1000);
    expect(points[4].profit, 600);
    expect(points[4].purchases, 250);
    for (final i in [0, 1, 3]) {
      expect(points[i].revenue, 0, reason: 'bucket $i revenue');
      expect(points[i].profit, 0, reason: 'bucket $i profit');
      expect(points[i].purchases, 0, reason: 'bucket $i purchases');
    }
    // The buckets sum back to the period summary exactly.
    final summary = await ReportDao(db).getFinancialSummary(
      pharmacyId,
      startDate: DateTime.fromMillisecondsSinceEpoch(range.startMs),
      endDate: DateTime.fromMillisecondsSinceEpoch(range.endMs - 1),
    );
    expect(
      points.fold<double>(0, (s, p) => s + p.revenue),
      summary.netSales,
    );
    expect(
      points.fold<double>(0, (s, p) => s + p.profit),
      summary.grossProfit,
    );
  });

  testWidgets('KPI cards: exact figures + previous-period comparisons', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('Net Sales'), findsOneWidget);
    expect(find.text(AppFormatters.currency(1300)), findsWidgets);
    expect(find.text(AppFormatters.currency(520)), findsOneWidget);
    expect(find.text(AppFormatters.currency(780)), findsOneWidget);
    expect(find.text('60.0%'), findsOneWidget);
    // Revenue, COGS and profit all grew exactly +160.0%; the margin
    // comparison is a percentage-point difference (60% vs 60%).
    expect(
      find.textContaining('+160.0% vs previous period'),
      findsNWidgets(3),
    );
    expect(find.textContaining('0.0 pp vs previous period'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('all-time filter: comparisons are honestly absent', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(find.byType(DropdownButton<int>));
    await settle(tester);
    await tester.tap(find.text('All Time').last);
    await settle(tester);

    // All three sales now count (1300 + 500).
    expect(find.text(AppFormatters.currency(1800)), findsWidgets);
    expect(find.textContaining('vs previous period'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('payment donut: legend amounts, shares, centre total', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('Payment Methods'), findsOneWidget);
    expect(find.text('Cash'), findsWidgets);
    expect(find.text('2 Transactions'), findsOneWidget);
    expect(find.text(AppFormatters.currency(900)), findsOneWidget);
    expect(find.text('69.2%'), findsOneWidget);
    expect(find.text('Credit / Debit Card'), findsOneWidget);
    expect(find.text('1 Transactions'), findsOneWidget);
    expect(find.text(AppFormatters.currency(400)), findsOneWidget);
    expect(find.text('30.8%'), findsOneWidget);
    // Centre total: the legend sum, equal to net sales (E7 invariant).
    expect(find.text('Total Sales'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('top selling: ranking order and quantities', (tester) async {
    await pumpPage(tester);

    expect(find.text('Top Selling Medicines'), findsOneWidget);
    final amox = find.text('Amoxicillin');
    final panadol = find.text('Panadol');
    expect(amox, findsWidgets);
    expect(panadol, findsWidgets);
    // Ranked by quantity sold: Amoxicillin (10) above Panadol (6).
    expect(
      tester.getTopLeft(amox.first).dy,
      lessThan(tester.getTopLeft(panadol.first).dy),
    );
    expect(find.text('10'), findsWidgets);
    expect(find.text('6'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('inventory health: classification sums + expired value', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('Inventory Health'), findsOneWidget);
    expect(find.text('Safe Stock'), findsOneWidget);
    expect(find.text('100'), findsWidgets);
    expect(find.text('(55.6%)'), findsOneWidget);
    expect(find.text('Expiring soon'), findsWidgets);
    expect(find.text('(27.8%)'), findsOneWidget);
    expect(find.text('Expired'), findsOneWidget);
    expect(find.text('(16.7%)'), findsOneWidget);
    expect(find.text('180'), findsOneWidget); // centre total items
    // Expired stock value: 30 units x purchase price 10 = 300.
    expect(find.text('Expired Stock Value'), findsOneWidget);
    expect(find.text(AppFormatters.currency(300)), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('watchlist: low-stock rows, then near-expiry rows', (
    tester,
  ) async {
    await pumpPage(tester);

    // Low Stock sub-tab is the default: Panadol usable 50 <= reorder
    // 60 is the only low-stock medicine.
    expect(find.text('Low Stock (1)'), findsOneWidget);
    expect(find.text('Near Expiry (1)'), findsOneWidget);
    expect(find.text('Low Stock'), findsOneWidget); // the row badge
    expect(find.text('B-2026-02'), findsNothing); // not on this tab

    // The watchlist sits below the fold of the scrolling page:
    // scroll the pill into view before tapping it.
    await tester.ensureVisible(find.text('Near Expiry (1)'));
    await settle(tester);
    await tester.tap(find.text('Near Expiry (1)'));
    await settle(tester);

    expect(find.text('B-2026-02'), findsOneWidget);
    final expiry = PharmacyTime.expiryDatePlusDays(
      PharmacyTime.todayExpiryString(),
      30,
    );
    expect(
      find.text(AppFormatters.dateCalendar(expiryStringToDate(expiry))),
      findsOneWidget,
    );
    // The row badge — plus the health donut's legend row, which
    // uses the same 'expiryStatusSoon' label.
    expect(find.text('Expiring soon'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('recent transactions: period rows, most recent first', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('INV-A1'), findsOneWidget);
    expect(find.text('INV-C1'), findsOneWidget);
    // 45 days old: outside the 30-day period, so not listed.
    expect(find.text('INV-B1'), findsNothing);
    expect(find.text('Cashier One'), findsNWidgets(2));
    expect(find.text(AppFormatters.currency(1000)), findsWidgets);
    expect(
      tester.getTopLeft(find.text('INV-A1')).dy,
      lessThan(tester.getTopLeft(find.text('INV-C1')).dy),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('export: header button writes the workbook', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('Export Excel (.xlsx)'));
    await settle(tester);

    expect(find.textContaining('Excel report saved to:'), findsOneWidget);
    final written = docsDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.xlsx'))
        .toList();
    expect(written, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('responsive: no overflow at desktop and narrow widths', (
    tester,
  ) async {
    for (final size in const [
      Size(1440, 900),
      Size(1024, 800),
      Size(768, 700),
      Size(640, 700),
    ]) {
      await pumpPage(tester, size: size);
      expect(
        tester.takeException(),
        isNull,
        reason: 'overflow at ${size.width}x${size.height}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('arabic RTL: sections render localized, no overflow', (
    tester,
  ) async {
    await pumpPage(tester, locale: const Locale('ar'));

    expect(find.text('صافي المبيعات'), findsOneWidget); // net sales KPI
    expect(find.text('طرق الدفع'), findsOneWidget); // payment methods
    expect(find.text('المعاملات'), findsOneWidget); // transactions
    expect(find.text('تقرير المخزون'), findsOneWidget); // stock report
    final ctx = tester.element(find.byType(ReportsPage));
    expect(Directionality.of(ctx), TextDirection.rtl);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

String _monthAbbr(int month) {
  const abbr = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return abbr[month - 1];
}

class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}
