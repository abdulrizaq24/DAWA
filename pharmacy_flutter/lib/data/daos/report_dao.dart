import 'package:drift/drift.dart';

import '../../core/utils/pharmacy_time.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../../domain/enums/app_enums.dart';
import '../database/database.dart';

class SalesFinancialSummary {
  final double grossSales;
  final double totalDiscount;
  final double totalTax;
  final double netSales;
  final double totalCogs;
  final double grossProfit;
  final double grossMarginPercentage;
  final int totalTransactions;

  const SalesFinancialSummary({
    required this.grossSales,
    required this.totalDiscount,
    required this.totalTax,
    required this.netSales,
    required this.totalCogs,
    required this.grossProfit,
    required this.grossMarginPercentage,
    required this.totalTransactions,
  });
}

class TopSellingMedicine {
  final String medicineId;
  final String medicineName;
  final double totalQuantity;
  final double totalRevenue;

  const TopSellingMedicine({
    required this.medicineId,
    required this.medicineName,
    required this.totalQuantity,
    required this.totalRevenue,
  });
}

class PaymentMethodSummary {
  final PaymentMethod method;
  final double totalAmount;
  final int transactionCount;

  const PaymentMethodSummary({
    required this.method,
    required this.totalAmount,
    required this.transactionCount,
  });
}

/// One row of the current-state stock report (Phase E7, B-5/C-8).
/// Quantities are domain values (storage converted once). [usableQuantity]
/// counts only stock FEFO could sell (non-expired batches, pharmacy
/// calendar); [physicalQuantity] counts everything on the shelf,
/// expired included — the two deliberately differ.
class StockReportRow {
  final String medicineId;
  final String medicineName;
  final String categoryName;
  final double usableQuantity;
  final double physicalQuantity;
  final double reorderLevel;

  /// Usable stock at or below the reorder level — the exact E2
  /// low-stock predicate (`InventoryDao.getLowStockMedicines`).
  final bool isLowStock;

  const StockReportRow({
    required this.medicineId,
    required this.medicineName,
    required this.categoryName,
    required this.usableQuantity,
    required this.physicalQuantity,
    required this.reorderLevel,
    required this.isLowStock,
  });
}

/// One row of the current-state expiry report (Phase E7, B-5/C-8):
/// a batch that still holds stock, classified on the pharmacy
/// calendar via [PharmacyTime.classifyExpiry] (Phase E3).
class ExpiryReportRow {
  final String medicineId;
  final String medicineName;
  final String batchNumber;
  final String expiryDate;
  final double quantity;
  final BatchExpiryClass classification;

  const ExpiryReportRow({
    required this.medicineId,
    required this.medicineName,
    required this.batchNumber,
    required this.expiryDate,
    required this.quantity,
    required this.classification,
  });
}

abstract class IReportDao {
  Future<SalesFinancialSummary> getFinancialSummary(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
  });
  Future<List<TopSellingMedicine>> getTopSellingMedicines(
    String pharmacyId, {
    int limit = 10,
    DateTime? startDate,
    DateTime? endDate,
  });
  Future<List<PaymentMethodSummary>> getPaymentMethodSummaries(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
  });

  /// Current-state stock report: one row per ACTIVE medicine of the
  /// pharmacy (the population `InventoryDao.getLowStockMedicines`
  /// uses). NOT date-ranged — stock is a snapshot, not a period.
  Future<List<StockReportRow>> getStockReport(String pharmacyId);

  /// Current-state expiry report: every batch of the pharmacy that
  /// still holds stock, oldest expiry first. NOT date-ranged.
  Future<List<ExpiryReportRow>> getExpiryReport(String pharmacyId);

  /// Capital tied up in expired stock: Σ purchasePrice × remaining
  /// quantity over expired batches. NEVER the selling price.
  Future<double> getExpiredStockValue(String pharmacyId);
}

class ReportDao implements IReportDao {
  final AppDatabase _db;

  const ReportDao(this._db);

  @override
  Future<SalesFinancialSummary> getFinancialSummary(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final query = _db.select(_db.sales)
      ..where(
        (tbl) =>
            tbl.pharmacyId.equals(pharmacyId) &
            tbl.status.equals(SaleStatus.completed.index),
      );

    if (startDate != null) {
      query.where(
        (tbl) => tbl.saleDate.isBiggerOrEqualValue(dateTimeToMs(startDate)),
      );
    }
    if (endDate != null) {
      query.where(
        (tbl) => tbl.saleDate.isSmallerOrEqualValue(dateTimeToMs(endDate)),
      );
    }

    final sales = await query.get();
    if (sales.isEmpty) {
      return const SalesFinancialSummary(
        grossSales: 0.0,
        totalDiscount: 0.0,
        totalTax: 0.0,
        netSales: 0.0,
        totalCogs: 0.0,
        grossProfit: 0.0,
        grossMarginPercentage: 0.0,
        totalTransactions: 0,
      );
    }

    // Accumulate in storage units (money x100) to stay exact, convert once.
    int grossSalesStorage = 0;
    int totalDiscountStorage = 0;
    int totalTaxStorage = 0;
    int netSalesStorage = 0;

    for (final s in sales) {
      grossSalesStorage += s.subtotal;
      totalDiscountStorage += s.discount;
      totalTaxStorage += s.tax;
      netSalesStorage += s.total;
    }

    final grossSales = ScaledValueConverter.storageToMoney(grossSalesStorage);
    final totalDiscount = ScaledValueConverter.storageToMoney(
      totalDiscountStorage,
    );
    final totalTax = ScaledValueConverter.storageToMoney(totalTaxStorage);
    final netSales = ScaledValueConverter.storageToMoney(netSalesStorage);

    // Hitung COGS akurat dari batch yang terjual
    final saleIds = sales.map((s) => s.id).toList();
    final batchAllocationsQuery = _db.select(_db.saleItemBatches).join([
      innerJoin(
        _db.saleItems,
        _db.saleItems.id.equalsExp(_db.saleItemBatches.saleItemId),
      ),
      innerJoin(
        _db.batches,
        _db.batches.id.equalsExp(_db.saleItemBatches.batchId),
      ),
    ])..where(_db.saleItems.saleId.isIn(saleIds));

    final allocationRows = await batchAllocationsQuery.get();
    double totalCogs = 0.0;
    for (final row in allocationRows) {
      final allocated = row.readTable(_db.saleItemBatches);
      final batch = row.readTable(_db.batches);
      totalCogs +=
          ScaledValueConverter.storageToQuantity(allocated.quantity) *
          ScaledValueConverter.storageToMoney(batch.purchasePrice);
    }

    final grossProfit = (netSales - totalTax) - totalCogs;
    final revenueBeforeTax = netSales - totalTax;
    final marginPct = revenueBeforeTax > 0
        ? (grossProfit / revenueBeforeTax) * 100
        : 0.0;

    return SalesFinancialSummary(
      grossSales: grossSales,
      totalDiscount: totalDiscount,
      totalTax: totalTax,
      netSales: netSales,
      totalCogs: totalCogs,
      grossProfit: grossProfit,
      grossMarginPercentage: marginPct,
      totalTransactions: sales.length,
    );
  }

  @override
  Future<List<TopSellingMedicine>> getTopSellingMedicines(
    String pharmacyId, {
    int limit = 10,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final query =
        _db.select(_db.saleItems).join([
          innerJoin(_db.sales, _db.sales.id.equalsExp(_db.saleItems.saleId)),
          innerJoin(
            _db.medicines,
            _db.medicines.id.equalsExp(_db.saleItems.medicineId),
          ),
        ])..where(
          _db.sales.pharmacyId.equals(pharmacyId) &
              _db.sales.status.equals(SaleStatus.completed.index),
        );

    if (startDate != null) {
      query.where(
        _db.sales.saleDate.isBiggerOrEqualValue(dateTimeToMs(startDate)),
      );
    }
    if (endDate != null) {
      query.where(
        _db.sales.saleDate.isSmallerOrEqualValue(dateTimeToMs(endDate)),
      );
    }

    final rows = await query.get();
    final map = <String, _AggregatedMedicine>{};

    for (final row in rows) {
      final item = row.readTable(_db.saleItems);
      final med = row.readTable(_db.medicines);

      if (!map.containsKey(med.id)) {
        map[med.id] = _AggregatedMedicine(
          id: med.id,
          name: med.name,
          quantityStorage: 0,
          revenueStorage: 0,
        );
      }
      final current = map[med.id]!;
      current.quantityStorage += item.quantity;
      current.revenueStorage += item.total;
    }

    final list = map.values.toList()
      ..sort((a, b) => b.quantityStorage.compareTo(a.quantityStorage));

    return list.take(limit).map((agg) {
      return TopSellingMedicine(
        medicineId: agg.id,
        medicineName: agg.name,
        totalQuantity: ScaledValueConverter.storageToQuantity(
          agg.quantityStorage,
        ),
        totalRevenue: ScaledValueConverter.storageToMoney(agg.revenueStorage),
      );
    }).toList();
  }

  @override
  Future<List<PaymentMethodSummary>> getPaymentMethodSummaries(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final query =
        _db.select(_db.payments).join([
          innerJoin(_db.sales, _db.sales.id.equalsExp(_db.payments.saleId)),
        ])..where(
          _db.sales.pharmacyId.equals(pharmacyId) &
              _db.sales.status.equals(SaleStatus.completed.index) &
              _db.payments.status.equals(PaymentStatus.completed.index),
        );

    if (startDate != null) {
      query.where(
        _db.sales.saleDate.isBiggerOrEqualValue(dateTimeToMs(startDate)),
      );
    }
    if (endDate != null) {
      query.where(
        _db.sales.saleDate.isSmallerOrEqualValue(dateTimeToMs(endDate)),
      );
    }

    final rows = await query.get();
    final map = <PaymentMethod, _AggregatedPayment>{};

    for (final row in rows) {
      final payment = row.readTable(_db.payments);
      final method = payment.paymentMethod;

      if (!map.containsKey(method)) {
        map[method] = _AggregatedPayment(
          method: method,
          totalStorage: 0,
          count: 0,
        );
      }
      final agg = map[method]!;
      agg.totalStorage += payment.amount;
      agg.count += 1;
    }

    return map.values.map((agg) {
      return PaymentMethodSummary(
        method: agg.method,
        totalAmount: ScaledValueConverter.storageToMoney(agg.totalStorage),
        transactionCount: agg.count,
      );
    }).toList();
  }

  @override
  Future<List<StockReportRow>> getStockReport(String pharmacyId) async {
    // Active medicines with their category names (the low-stock
    // population), then every batch of the pharmacy grouped in
    // memory — the same one-query grouping BatchDao's stock map
    // uses (Phase E4), so usable/physical figures can never come
    // from inconsistent reads.
    final medQuery = _db.select(_db.medicines).join([
      leftOuterJoin(
        _db.categories,
        _db.categories.id.equalsExp(_db.medicines.categoryId),
      ),
    ])..where(
      _db.medicines.pharmacyId.equals(pharmacyId) &
          _db.medicines.isActive.equals(true),
    );
    final medRows = await medQuery.get();

    final batches = await (_db.select(
      _db.batches,
    )..where((tbl) => tbl.pharmacyId.equals(pharmacyId))).get();

    final today = PharmacyTime.todayExpiryString();
    final usableByMedicine = <String, int>{};
    final physicalByMedicine = <String, int>{};
    for (final b in batches) {
      physicalByMedicine[b.medicineId] =
          (physicalByMedicine[b.medicineId] ?? 0) + b.currentQuantity;
      // Usable = the FEFO sellability predicate verbatim (BatchDao):
      // quantity on hand and not expired on the pharmacy calendar.
      if (b.currentQuantity > 0 && b.expiryDate.compareTo(today) >= 0) {
        usableByMedicine[b.medicineId] =
            (usableByMedicine[b.medicineId] ?? 0) + b.currentQuantity;
      }
    }

    final rows = <StockReportRow>[];
    for (final row in medRows) {
      final med = row.readTable(_db.medicines);
      final category = row.readTableOrNull(_db.categories);
      final usableStorage = usableByMedicine[med.id] ?? 0;
      rows.add(
        StockReportRow(
          medicineId: med.id,
          medicineName: med.name,
          categoryName: category?.name ?? '',
          usableQuantity: ScaledValueConverter.storageToQuantity(
            usableStorage,
          ),
          physicalQuantity: ScaledValueConverter.storageToQuantity(
            physicalByMedicine[med.id] ?? 0,
          ),
          reorderLevel: ScaledValueConverter.storageToQuantity(
            med.reorderLevel,
          ),
          // E2 comparison in storage units (both x1000): at the
          // reorder level IS low stock.
          isLowStock: usableStorage <= med.reorderLevel,
        ),
      );
    }
    rows.sort((a, b) => a.medicineName.compareTo(b.medicineName));
    return rows;
  }

  @override
  Future<List<ExpiryReportRow>> getExpiryReport(String pharmacyId) async {
    final query = _db.select(_db.batches).join([
      innerJoin(
        _db.medicines,
        _db.medicines.id.equalsExp(_db.batches.medicineId),
      ),
    ])..where(
      _db.batches.pharmacyId.equals(pharmacyId) &
          _db.batches.currentQuantity.isBiggerThanValue(0),
    );
    final rows = await query.get();
    // Drift joins do not order across tables portably; sort in
    // memory on the canonical TEXT date (lexicographic ==
    // chronological for yyyy-MM-dd).
    rows.sort(
      (a, b) => a
          .readTable(_db.batches)
          .expiryDate
          .compareTo(b.readTable(_db.batches).expiryDate),
    );
    return rows.map((row) {
      final batch = row.readTable(_db.batches);
      final med = row.readTable(_db.medicines);
      return ExpiryReportRow(
        medicineId: med.id,
        medicineName: med.name,
        batchNumber: batch.batchNumber,
        expiryDate: batch.expiryDate,
        quantity: ScaledValueConverter.storageToQuantity(
          batch.currentQuantity,
        ),
        classification: PharmacyTime.classifyExpiry(batch.expiryDate),
      );
    }).toList();
  }

  @override
  Future<double> getExpiredStockValue(String pharmacyId) async {
    // The expired population is BatchDao.getExpiredBatches verbatim:
    // stock still on hand whose expiry date is before pharmacy-today.
    final today = PharmacyTime.todayExpiryString();
    final batches =
        await (_db.select(_db.batches)..where(
              (tbl) =>
                  tbl.pharmacyId.equals(pharmacyId) &
                  tbl.currentQuantity.isBiggerThanValue(0) &
                  tbl.expiryDate.isSmallerThanValue(today),
            ))
            .get();

    // Accumulate in STORAGE integers, convert once at the end — the
    // discipline getFinancialSummary applies to its sums. The
    // product purchasePrice(x100) x quantity(x1000) is in
    // milli-cents (x100000); dividing by 1000 lands on storage
    // money (x100). The division rounds half-up away from zero,
    // the codebase's runtime money-rounding rule
    // (ScaledValueConverter.moneyToStorage), so a 499.5-cent exact
    // product is worth 500 cents, never 499.
    var milliCents = 0;
    for (final b in batches) {
      milliCents += b.purchasePrice * b.currentQuantity;
    }
    final cents = milliCents >= 0
        ? (milliCents + 500) ~/ 1000
        : -((-milliCents + 500) ~/ 1000);
    return ScaledValueConverter.storageToMoney(cents);
  }
}

class _AggregatedMedicine {
  final String id;
  final String name;
  int quantityStorage;
  int revenueStorage;

  _AggregatedMedicine({
    required this.id,
    required this.name,
    required this.quantityStorage,
    required this.revenueStorage,
  });
}

class _AggregatedPayment {
  final PaymentMethod method;
  int totalStorage;
  int count;

  _AggregatedPayment({
    required this.method,
    required this.totalStorage,
    required this.count,
  });
}
