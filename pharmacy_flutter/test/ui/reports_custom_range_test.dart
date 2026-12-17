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
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/report_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/export_service.dart';
import 'package:pharmacy_flutter/ui/reports/reports_page.dart';
import 'package:timezone/timezone.dart' as tz;

/// Phase E7 widget coverage (findings B-3 / B-4 / B-5): the custom
/// date range, the payment-method + transaction sections, and the
/// stock/expiry snapshot — all against recording DAOs so the exact
/// bounds crossing the page→DAO boundary are asserted, not inferred.
///
/// The pharmacy lives in Pacific/Kiritimati (UTC+14) while the test
/// device zone is UTC: a picked calendar day and the pharmacy day of
/// the same instant differ, so a bound computed in the wrong zone
/// fails these assertions by hours.
void main() {
  const pharmacyId = 'ph-e7-ui';
  const userId = 'user-e7-ui';

  late AppDatabase db;
  late Directory docsDir;
  late RecordingReportDao reportDao;
  late RecordingSaleDao saleDao;
  late RecordingExportService exportService;
  late Pharmacy pharmacy;
  late User user;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    reportDao = RecordingReportDao(db);
    saleDao = RecordingSaleDao(db);
    exportService = RecordingExportService(
      AuthorizationService(AuthDao(db)),
    );

    docsDir = await Directory.systemTemp.createTemp('e7-docs');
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

    await db.into(db.pharmacies).insert(
      const PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: drift.Value('E7 UI Pharmacy'),
        timezone: drift.Value('Pacific/Kiritimati'),
      ),
    );
    await db.into(db.roles).insert(
      const RolesCompanion(
        id: drift.Value('role-admin'),
        name: drift.Value(RoleName.admin),
      ),
    );
    await db.into(db.users).insert(
      const UsersCompanion(
        id: drift.Value(userId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value('role-admin'),
        name: drift.Value('Admin'),
        username: drift.Value('admin'),
        passwordHash: drift.Value('hash'),
      ),
    );
    pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    user = await (db.select(
      db.users,
    )..where((t) => t.id.equals(userId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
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
        reportDaoProvider.overrideWithValue(reportDao),
        saleDaoProvider.overrideWithValue(saleDao),
        exportServiceProvider.overrideWithValue(exportService),
        authStateProvider.overrideWith(
          (ref) => FixedAuthNotifier(
            ref,
            AuthState(currentUser: user, currentPharmacy: pharmacy),
          ),
        ),
      ],
      child: MaterialApp(
        locale: locale,
        supportedLocales: [Locale('en'), Locale('ar')],
        localizationsDelegates: [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: ReportsPage(),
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
  }) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(locale: locale));
    await settle(tester);
  }

  Future<void> selectCustom(WidgetTester tester) async {
    await tester.tap(find.byType(DropdownButton<int>));
    await settle(tester);
    await tester.tap(find.text('Custom Range').last);
    await settle(tester);
    expect(find.byType(OutlinedButton), findsNWidgets(2));
  }

  /// Types a date into the [index]-th picker (0 = start, 1 = end)
  /// through the picker's input mode — deterministic across months,
  /// unlike tapping day cells (adjacent-month days duplicate).
  Future<void> pickDay(
    WidgetTester tester,
    int index,
    String mmddyyyy,
  ) async {
    await tester.tap(find.byType(OutlinedButton).at(index));
    await settle(tester);
    await tester.tap(find.byTooltip('Switch to input'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField), mmddyyyy);
    await tester.tap(find.text('OK'));
    await settle(tester);
  }

  int kiritimatiDayStartMs(int y, int m, int d) =>
      tz.TZDateTime(tz.getLocation('Pacific/Kiritimati'), y, m, d)
          .millisecondsSinceEpoch;

  testWidgets('sections render: payments, transactions, snapshot', (
    tester,
  ) async {
    await pumpPage(tester);

    // Payment-method section (B-4).
    expect(find.text('Payment Methods'), findsOneWidget);
    expect(find.text('Cash'), findsWidgets); // method + txn payment cell
    expect(find.text('2 Transactions'), findsOneWidget);

    // Transaction list (B-5) from the same completed-only fetch.
    expect(find.text('INV-T1'), findsOneWidget);
    expect(find.text('Cashier One'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);

    // Stock/expiry snapshot (B-5/C-8), labelled as current state.
    expect(find.text('Stock Report'), findsOneWidget);
    expect(find.text('Med One'), findsWidgets);
    expect(find.text('Low Stock'), findsOneWidget);
    expect(
      find.text(AppFormatters.currency(12.5)),
      findsOneWidget,
    ); // expired-stock value figure
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('arabic locale: E7 sections render in Arabic, RTL', (
    tester,
  ) async {
    await pumpPage(tester, locale: const Locale('ar'));

    // The E7 section headings come from the AR map, not fallbacks.
    expect(find.text('طرق الدفع'), findsOneWidget); // payment methods
    expect(find.text('المعاملات'), findsOneWidget); // transactions
    expect(find.text('تقرير المخزون'), findsOneWidget); // stock report
    expect(
      find.text('قائمة مراقبة انخفاض المخزون وقرب انتهاء الصلاحية'),
      findsOneWidget,
    ); // watchlist (C-5.9: the expiry-report section became the
    // inventory-health + watchlist composition)
    // Framework directionality flips with the locale.
    final ctx = tester.element(find.byType(ReportsPage));
    expect(Directionality.of(ctx), TextDirection.rtl);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('custom range: exact pharmacy-day bounds everywhere', (
    tester,
  ) async {
    await pumpPage(tester);
    await selectCustom(tester);

    // A month boundary: Jan 31 -> Feb 1, 2026.
    await pickDay(tester, 0, '01/31/2026');
    await pickDay(tester, 1, '02/01/2026');

    final reportCallsBefore = reportDao.datedCalls.length;
    final saleCallsBefore = saleDao.datedCalls.length;
    await tester.tap(find.text('Apply'));
    await settle(tester);

    final expectedStart = kiritimatiDayStartMs(2026, 1, 31);
    // Day-range end for Feb 1 = start of Feb 2 (pharmacy time); the
    // page passes inclusive bounds, i.e. end - 1 ms.
    final expectedEnd = kiritimatiDayStartMs(2026, 2, 2) - 1;

    final newReportCalls = reportDao.datedCalls
        .skip(reportCallsBefore)
        .toList();
    final newSaleCalls = saleDao.datedCalls.skip(saleCallsBefore).toList();
    expect(newReportCalls, isNotEmpty);
    expect(newSaleCalls, isNotEmpty);
    // The export population — the FIRST summary / top / payments
    // calls (the stored future fires them first, in order) and the
    // sales fetch — crosses with the exact applied bounds (B-3).
    void expectExactBounds(DatedCall call) {
      expect(
        call.start?.millisecondsSinceEpoch,
        expectedStart,
        reason: '${call.method} start bound',
      );
      expect(
        call.end?.millisecondsSinceEpoch,
        expectedEnd,
        reason: '${call.method} end bound',
      );
    }

    expectExactBounds(
      newReportCalls.firstWhere((c) => c.method == 'summary'),
    );
    expectExactBounds(newReportCalls.firstWhere((c) => c.method == 'top'));
    expectExactBounds(
      newReportCalls.firstWhere((c) => c.method == 'payments'),
    );
    for (final call in newSaleCalls) {
      expectExactBounds(call);
    }
    // C-5.9 added two more summary consumers over the same DAO: the
    // previous-period comparison (bounds shifted by the range
    // length) and the per-bucket trend summaries (sub-ranges of the
    // applied range). Their bounds are not the applied bounds, but
    // they must still be exact pharmacy-day bounds — a start at a
    // Kiritimati midnight, an end one millisecond before one —
    // never rolling 24-hour or device-zone bounds.
    const dayMs = 24 * 60 * 60 * 1000;
    const kiritimatiOffsetMs = 14 * 60 * 60 * 1000;
    for (final call in newReportCalls) {
      final start = call.start?.millisecondsSinceEpoch;
      final end = call.end?.millisecondsSinceEpoch;
      if (start != null) {
        expect(
          (start + kiritimatiOffsetMs) % dayMs,
          0,
          reason: '${call.method} start is a pharmacy midnight',
        );
      }
      if (end != null) {
        expect(
          (end + 1 + kiritimatiOffsetMs) % dayMs,
          0,
          reason: '${call.method} end is a pharmacy midnight - 1ms',
        );
      }
    }
    // Summary, top-selling AND payment summaries all moved.
    expect(
      newReportCalls.map((c) => c.method),
      containsAll(<String>['summary', 'top', 'payments']),
    );

    // The export consumes the same page state: the payment block and
    // the snapshot travel with it, and the file is really written.
    await tester.tap(find.text('Export Excel (.xlsx)'));
    await settle(tester);
    expect(exportService.capturedPaymentSummaries, isNotNull);
    expect(exportService.capturedPaymentSummaries!.single.method,
        PaymentMethod.cash);
    expect(exportService.capturedStockRows, isNotNull);
    expect(exportService.capturedExpiredStockValue, 12.5);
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

  testWidgets('same-day custom range covers exactly that pharmacy day', (
    tester,
  ) async {
    await pumpPage(tester);
    await selectCustom(tester);
    await pickDay(tester, 0, '03/15/2026');
    await pickDay(tester, 1, '03/15/2026');
    await tester.tap(find.text('Apply'));
    await settle(tester);

    final last = reportDao.datedCalls.last;
    expect(last.start?.millisecondsSinceEpoch,
        kiritimatiDayStartMs(2026, 3, 15));
    expect(last.end?.millisecondsSinceEpoch,
        kiritimatiDayStartMs(2026, 3, 16) - 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('invalid custom range: error shown, no query runs', (
    tester,
  ) async {
    await pumpPage(tester);
    await selectCustom(tester);
    await pickDay(tester, 0, '02/10/2026');
    await pickDay(tester, 1, '02/01/2026'); // end before start

    final reportCallsBefore = reportDao.datedCalls.length;
    final saleCallsBefore = saleDao.datedCalls.length;
    await tester.tap(find.text('Apply'));
    await settle(tester);

    expect(
      find.text('End date cannot be before start date.'),
      findsOneWidget,
    );
    expect(reportDao.datedCalls.length, reportCallsBefore);
    expect(saleDao.datedCalls.length, saleCallsBefore);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

typedef DatedCall = ({String method, DateTime? start, DateTime? end});

/// Records every dated call's bounds and answers with canned data.
class RecordingReportDao extends ReportDao {
  RecordingReportDao(super.db);

  final List<DatedCall> datedCalls = [];

  static const _summary = SalesFinancialSummary(
    grossSales: 500,
    totalDiscount: 0,
    totalTax: 0,
    netSales: 500,
    totalCogs: 200,
    grossProfit: 300,
    grossMarginPercentage: 60,
    totalTransactions: 2,
  );

  @override
  Future<SalesFinancialSummary> getFinancialSummary(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    datedCalls.add((method: 'summary', start: startDate, end: endDate));
    return _summary;
  }

  @override
  Future<List<TopSellingMedicine>> getTopSellingMedicines(
    String pharmacyId, {
    int limit = 10,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    datedCalls.add((method: 'top', start: startDate, end: endDate));
    return const [];
  }

  @override
  Future<List<PaymentMethodSummary>> getPaymentMethodSummaries(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    datedCalls.add((method: 'payments', start: startDate, end: endDate));
    return const [
      PaymentMethodSummary(
        method: PaymentMethod.cash,
        totalAmount: 500,
        transactionCount: 2,
      ),
    ];
  }

  @override
  Future<List<StockReportRow>> getStockReport(String pharmacyId) async {
    return const [
      StockReportRow(
        medicineId: 'm1',
        medicineName: 'Med One',
        categoryName: 'General',
        usableQuantity: 3,
        physicalQuantity: 8,
        reorderLevel: 4,
        isLowStock: true,
      ),
    ];
  }

  @override
  Future<List<ExpiryReportRow>> getExpiryReport(String pharmacyId) async {
    return [
      ExpiryReportRow(
        medicineId: 'm1',
        medicineName: 'Med One',
        batchNumber: 'B-9',
        expiryDate: PharmacyTime.expiryDatePlusDays(
          PharmacyTime.todayExpiryString(),
          -1,
        ),
        quantity: 1.5,
        classification: BatchExpiryClass.expired,
      ),
    ];
  }

  @override
  Future<double> getExpiredStockValue(String pharmacyId) async => 12.5;
}

/// Records the completed-only sales fetch; returns one canned sale.
class RecordingSaleDao extends SaleDao {
  RecordingSaleDao(super.db);

  final List<DatedCall> datedCalls = [];

  @override
  Future<List<SaleWithDetails>> getAll(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
    SaleStatus? status,
  }) async {
    datedCalls.add((method: 'sales', start: startDate, end: endDate));
    final t = DateTime(2026, 6, 15).millisecondsSinceEpoch;
    return [
      SaleWithDetails(
        sale: Sale(
          id: 'sale-t1',
          pharmacyId: pharmacyId,
          soldById: 'user-1',
          invoiceNumber: 'INV-T1',
          subtotal: ScaledValueConverter.moneyToStorage(500),
          discount: 0,
          tax: 0,
          total: ScaledValueConverter.moneyToStorage(500),
          status: SaleStatus.completed,
          saleDate: t,
          createdAt: t,
          updatedAt: t,
        ),
        soldBy: User(
          id: 'user-1',
          pharmacyId: pharmacyId,
          roleId: 'role-1',
          name: 'Cashier One',
          username: 'cashier',
          passwordHash: 'hash',
          isActive: true,
          createdAt: t,
          updatedAt: t,
        ),
        items: const [],
        payments: [
          Payment(
            id: 'pay-1',
            saleId: 'sale-t1',
            paymentMethod: PaymentMethod.cash,
            amount: ScaledValueConverter.moneyToStorage(500),
            status: PaymentStatus.completed,
            paidAt: t,
            createdAt: t,
          ),
        ],
      ),
    ];
  }
}

/// Captures the workbook inputs instead of building a workbook.
class RecordingExportService extends ExportService {
  RecordingExportService(super.authz);

  List<PaymentMethodSummary>? capturedPaymentSummaries;
  List<StockReportRow>? capturedStockRows;
  double? capturedExpiredStockValue;

  @override
  Future<List<int>> generateSalesReportExcel({
    required SalesFinancialSummary summary,
    required List<TopSellingMedicine> topSelling,
    required List<SaleWithDetails> sales,
    required String requestedById,
    required AppLocalizations loc,
    List<PaymentMethodSummary>? paymentSummaries,
    List<StockReportRow>? stockRows,
    List<ExpiryReportRow>? expiryRows,
    double? expiredStockValue,
  }) async {
    capturedPaymentSummaries = paymentSummaries;
    capturedStockRows = stockRows;
    capturedExpiredStockValue = expiredStockValue;
    return const [1, 2, 3, 4];
  }
}
