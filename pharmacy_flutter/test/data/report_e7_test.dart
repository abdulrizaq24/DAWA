import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/daos/report_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';

/// Phase E7 DAO coverage (findings B-4 / B-5 / C-8): payment-method
/// summaries over the completed population, the current-state stock
/// and expiry reports, and the expired-stock valuation.
///
/// Valuation rule under test (ReportDao.getExpiredStockValue):
/// products purchasePrice_storage × currentQuantity_storage are
/// summed as INTEGERS (milli-cents: cents × milli-units), the sum is
/// divided by 1000 with half-up-away-from-zero rounding to whole
/// cents, and converted once via storageToMoney (÷100). Example:
/// pp 333 (3.33) × qty 1500 (1.5) = 499500 milli-cents → 500 cents
/// → 5.00.
void main() {
  const pharmacyId = 'ph-e7';
  const otherPharmacyId = 'ph-e7-other';
  const categoryId = 'cat-e7';

  late AppDatabase db;
  late ReportDao reportDao;

  int ms(DateTime d) => d.millisecondsSinceEpoch;
  final day = DateTime(2026, 6, 15, 12); // arbitrary in-range instant

  Future<void> seedPharmacy(String id) async {
    await db.into(db.pharmacies).insert(
      PharmaciesCompanion(
        id: drift.Value(id),
        name: drift.Value('P $id'),
        timezone: const drift.Value('Africa/Khartoum'),
      ),
    );
  }

  Future<void> seedMedicine(
    String id, {
    String pharmacy = pharmacyId,
    String name = 'Med',
    bool active = true,
    int reorderStorage = 0,
    int sellingStorage = 99900,
  }) async {
    await db.into(db.medicines).insert(
      MedicinesCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacy),
        categoryId: drift.Value(categoryId),
        name: drift.Value(name),
        dosageForm: const drift.Value('Tablet'),
        baseUnit: const drift.Value('Strip'),
        sellingPrice: drift.Value(sellingStorage),
        reorderLevel: drift.Value(reorderStorage),
        isActive: drift.Value(active),
      ),
    );
  }

  Future<void> seedBatch(
    String id,
    String medicineId, {
    String pharmacy = pharmacyId,
    required String expiry,
    required int purchaseStorage,
    required int qtyStorage,
  }) async {
    await db.into(db.batches).insert(
      BatchesCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacy),
        medicineId: drift.Value(medicineId),
        batchNumber: drift.Value('B-$id'),
        expiryDate: drift.Value(expiry),
        purchasePrice: drift.Value(purchaseStorage),
        receivedQuantity: drift.Value(qtyStorage),
        currentQuantity: drift.Value(qtyStorage),
      ),
    );
  }

  Future<void> seedSale(
    String id, {
    String pharmacy = pharmacyId,
    SaleStatus status = SaleStatus.completed,
    required int totalStorage,
    DateTime? when,
  }) async {
    final t = ms(when ?? day);
    await db.into(db.sales).insert(
      SalesCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacy),
        invoiceNumber: drift.Value('INV-$id'),
        subtotal: drift.Value(totalStorage),
        total: drift.Value(totalStorage),
        status: drift.Value(status),
        saleDate: drift.Value(t),
        createdAt: drift.Value(t),
        updatedAt: drift.Value(t),
      ),
    );
  }

  Future<void> seedPayment(
    String id,
    String saleId, {
    PaymentMethod method = PaymentMethod.cash,
    PaymentStatus status = PaymentStatus.completed,
    required int amountStorage,
  }) async {
    await db.into(db.payments).insert(
      PaymentsCompanion(
        id: drift.Value(id),
        saleId: drift.Value(saleId),
        paymentMethod: drift.Value(method),
        amount: drift.Value(amountStorage),
        status: drift.Value(status),
      ),
    );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    reportDao = ReportDao(db);
    await seedPharmacy(pharmacyId);
    await seedPharmacy(otherPharmacyId);
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
    await db.into(db.categories).insert(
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

  group('payment method summaries', () {
    test('aggregates per method; split payments count per row', () async {
      await seedSale('s1', totalStorage: 30000);
      await seedPayment('p1', 's1', amountStorage: 20000);
      await seedPayment('p2', 's1', amountStorage: 10000);
      await seedSale('s2', totalStorage: 5000);
      await seedPayment(
        'p3',
        's2',
        method: PaymentMethod.card,
        amountStorage: 5000,
      );

      final rows = await reportDao.getPaymentMethodSummaries(pharmacyId);
      final byMethod = {for (final r in rows) r.method: r};
      expect(byMethod.keys, {PaymentMethod.cash, PaymentMethod.card});
      // Two completed cash payment ROWS on one sale: total 300.00,
      // transaction count 2 (the count is payment rows, not sales).
      expect(byMethod[PaymentMethod.cash]!.totalAmount, 300.0);
      expect(byMethod[PaymentMethod.cash]!.transactionCount, 2);
      expect(byMethod[PaymentMethod.card]!.totalAmount, 50.0);
      expect(byMethod[PaymentMethod.card]!.transactionCount, 1);
    });

    test('excludes pending payments and non-completed sales', () async {
      await seedSale('ok', totalStorage: 10000);
      await seedPayment('p-ok', 'ok', amountStorage: 10000);
      await seedPayment(
        'p-pending',
        'ok',
        method: PaymentMethod.card,
        status: PaymentStatus.pending,
        amountStorage: 7000,
      );
      await seedSale(
        'voided',
        status: SaleStatus.voided,
        totalStorage: 99000,
      );
      await seedPayment(
        'p-voided',
        'voided',
        method: PaymentMethod.card,
        amountStorage: 99000,
      );

      final rows = await reportDao.getPaymentMethodSummaries(pharmacyId);
      expect(rows, hasLength(1));
      expect(rows.single.method, PaymentMethod.cash);
      expect(rows.single.totalAmount, 100.0);
    });

    test('respects the date range; empty range returns empty', () async {
      await seedSale('in', totalStorage: 10000, when: day);
      await seedPayment('p-in', 'in', amountStorage: 10000);
      await seedSale(
        'out',
        totalStorage: 20000,
        when: day.subtract(const Duration(days: 40)),
      );
      await seedPayment('p-out', 'out', amountStorage: 20000);

      final inRange = await reportDao.getPaymentMethodSummaries(
        pharmacyId,
        startDate: day.subtract(const Duration(days: 1)),
        endDate: day.add(const Duration(days: 1)),
      );
      expect(inRange.single.totalAmount, 100.0);

      final empty = await reportDao.getPaymentMethodSummaries(
        pharmacyId,
        startDate: day.add(const Duration(days: 10)),
        endDate: day.add(const Duration(days: 11)),
      );
      expect(empty, isEmpty);
    });

    test('reconciles with net sales when all payments completed', () async {
      await seedSale('a', totalStorage: 30000);
      await seedPayment('pa1', 'a', amountStorage: 20000);
      await seedPayment(
        'pa2',
        'a',
        method: PaymentMethod.card,
        amountStorage: 10000,
      );
      await seedSale('b', totalStorage: 12345);
      await seedPayment(
        'pb',
        'b',
        method: PaymentMethod.mobilePayment,
        amountStorage: 12345,
      );

      final range = (
        start: day.subtract(const Duration(days: 1)),
        end: day.add(const Duration(days: 1)),
      );
      final summaries = await reportDao.getPaymentMethodSummaries(
        pharmacyId,
        startDate: range.start,
        endDate: range.end,
      );
      final summary = await reportDao.getFinancialSummary(
        pharmacyId,
        startDate: range.start,
        endDate: range.end,
      );
      final sum = summaries.fold<double>(0, (a, r) => a + r.totalAmount);
      // Reconciliation basis: every completed sale in range has all
      // of its payments completed and summing to its total.
      expect(sum, closeTo(summary.netSales, 0.001));
      expect(summary.netSales, closeTo(423.45, 0.001));
    });
  });

  group('stock report', () {
    test('usable excludes expired, physical includes it', () async {
      final today = PharmacyTime.todayExpiryString();
      await seedMedicine('m1', name: 'Alpha');
      await seedBatch(
        'b-exp',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, -5),
        purchaseStorage: 100,
        qtyStorage: ScaledValueConverter.quantityToStorage(5),
      );
      await seedBatch(
        'b-ok',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, 30),
        purchaseStorage: 100,
        qtyStorage: ScaledValueConverter.quantityToStorage(3),
      );

      final rows = await reportDao.getStockReport(pharmacyId);
      final row = rows.singleWhere((r) => r.medicineId == 'm1');
      expect(row.usableQuantity, 3.0);
      expect(row.physicalQuantity, 8.0);
      expect(row.categoryName, 'General');
      expect(row.isLowStock, isFalse); // reorder level 0, usable 3
    });

    test('low-stock flag at the threshold: usable == reorder is low',
        () async {
      final today = PharmacyTime.todayExpiryString();
      await seedMedicine(
        'm-low',
        name: 'LowMed',
        reorderStorage: ScaledValueConverter.quantityToStorage(4),
      );
      await seedBatch(
        'b-low',
        'm-low',
        expiry: PharmacyTime.expiryDatePlusDays(today, 30),
        purchaseStorage: 100,
        qtyStorage: ScaledValueConverter.quantityToStorage(4),
      );

      final rows = await reportDao.getStockReport(pharmacyId);
      final row = rows.singleWhere((r) => r.medicineId == 'm-low');
      expect(row.usableQuantity, 4.0);
      expect(row.reorderLevel, 4.0);
      expect(row.isLowStock, isTrue);
    });

    test('inactive medicines and other pharmacies are excluded', () async {
      await seedMedicine('m-off', name: 'Off', active: false);
      await seedMedicine('m-other', pharmacy: otherPharmacyId, name: 'Other');
      await seedMedicine('m-on', name: 'On');

      final rows = await reportDao.getStockReport(pharmacyId);
      expect(rows.map((r) => r.medicineId), ['m-on']);
    });
  });

  group('expiry report', () {
    test('classifies at pharmacy-today boundaries; skips empty batches',
        () async {
      final today = PharmacyTime.todayExpiryString();
      await seedMedicine('m1', name: 'Alpha');
      await seedBatch(
        'b-expired',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, -1),
        purchaseStorage: 100,
        qtyStorage: 1000,
      );
      await seedBatch(
        'b-soon',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, 30),
        purchaseStorage: 100,
        qtyStorage: 1000,
      );
      await seedBatch(
        'b-healthy',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, 90),
        purchaseStorage: 100,
        qtyStorage: 1000,
      );
      await seedBatch(
        'b-empty',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, -10),
        purchaseStorage: 100,
        qtyStorage: 0,
      );

      final rows = await reportDao.getExpiryReport(pharmacyId);
      final byBatch = {for (final r in rows) r.batchNumber: r};
      expect(byBatch.keys, {'B-b-expired', 'B-b-soon', 'B-b-healthy'});
      expect(byBatch['B-b-expired']!.classification, BatchExpiryClass.expired);
      expect(
        byBatch['B-b-soon']!.classification,
        BatchExpiryClass.expiringSoon,
      );
      expect(byBatch['B-b-healthy']!.classification, BatchExpiryClass.healthy);
      // Expiry order: oldest first.
      expect(rows.first.batchNumber, 'B-b-expired');
    });
  });

  group('expired stock value', () {
    test('milli-cent rounding: pp 333 x qty 1500 -> 5.00', () async {
      final today = PharmacyTime.todayExpiryString();
      await seedMedicine('m1', sellingStorage: 999999); // decoy
      await seedBatch(
        'b1',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, -3),
        purchaseStorage: 333,
        qtyStorage: 1500,
      );
      expect(await reportDao.getExpiredStockValue(pharmacyId), 5.0);
    });

    test('sums across batches; ignores healthy and empty batches',
        () async {
      final today = PharmacyTime.todayExpiryString();
      await seedMedicine('m1');
      await seedBatch(
        'b1',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, -3),
        purchaseStorage: 333,
        qtyStorage: 1500, // 499500 milli-cents
      );
      await seedBatch(
        'b2',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, -1),
        purchaseStorage: 100,
        qtyStorage: 2000, // 200000 milli-cents
      );
      await seedBatch(
        'b3',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, 30),
        purchaseStorage: 50000,
        qtyStorage: 9000, // healthy: excluded
      );
      await seedBatch(
        'b4',
        'm1',
        expiry: PharmacyTime.expiryDatePlusDays(today, -30),
        purchaseStorage: 50000,
        qtyStorage: 0, // empty: contributes 0
      );
      // (499500 + 200000) / 1000 = 699.5 -> half-up 700 cents -> 7.00
      expect(await reportDao.getExpiredStockValue(pharmacyId), 7.0);
    });

    test('other pharmacy expired stock is not counted', () async {
      final today = PharmacyTime.todayExpiryString();
      await seedMedicine('mx', pharmacy: otherPharmacyId);
      await seedBatch(
        'bx',
        'mx',
        pharmacy: otherPharmacyId,
        expiry: PharmacyTime.expiryDatePlusDays(today, -3),
        purchaseStorage: 10000,
        qtyStorage: 5000,
      );
      expect(await reportDao.getExpiredStockValue(pharmacyId), 0.0);
    });
  });
}
