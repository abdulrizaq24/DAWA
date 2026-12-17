import 'package:drift/drift.dart';

import '../../core/constants/app_constants.dart';
import '../../core/utils/pharmacy_time.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../database/database.dart';

abstract class IBatchDao {
  Future<List<Batche>> getAvailableBatchesFEFO(
    String pharmacyId,
    String medicineId,
  );
  Future<List<Batche>> getBatchesForMedicine(
    String pharmacyId,
    String medicineId,
  );
  Future<List<Batche>> getAllBatches(String pharmacyId);
  Future<Map<String, int>> getAvailableStockByMedicine(String pharmacyId);
  Stream<List<Batche>> watchBatchesForMedicine(
    String pharmacyId,
    String medicineId,
  );
  Future<List<Batche>> getExpiringBatches(
    String pharmacyId, {
    int daysThreshold = expiringSoonThresholdDays,
  });
  Future<List<Batche>> getExpiredBatches(String pharmacyId);
  Future<double> getTotalAvailableStock(String pharmacyId, String medicineId);
  Future<Batche?> getById(String id);
  Future<Batche> insert(BatchesCompanion entry);
  Future<bool> updateQuantity(String id, double newQuantity);
  Future<bool> updateExpiryDate(String id, String expiryDate);
}

class BatchDao implements IBatchDao {
  final AppDatabase _db;

  const BatchDao(this._db);

  /// Today as a canonical `yyyy-MM-dd` string, on the PHARMACY's
  /// configured calendar (Phase E3, finding C-6): a batch stays usable
  /// through the whole of its expiry date in the pharmacy timezone and
  /// becomes expired only when the pharmacy-local date advances past
  /// it. v2 stores expiry dates as TEXT in this format, so
  /// lexicographic comparison is chronological.
  String get _today => PharmacyTime.todayExpiryString();

  @override
  Future<List<Batche>> getAvailableBatchesFEFO(
    String pharmacyId,
    String medicineId,
  ) async {
    final query = _db.select(_db.batches)
      ..where(
        (tbl) =>
            tbl.pharmacyId.equals(pharmacyId) &
            tbl.medicineId.equals(medicineId) &
            tbl.currentQuantity.isBiggerThanValue(0) &
            tbl.expiryDate.isBiggerOrEqualValue(_today),
      )
      ..orderBy([(tbl) => OrderingTerm.asc(tbl.expiryDate)]);
    return query.get();
  }

  @override
  Future<List<Batche>> getBatchesForMedicine(
    String pharmacyId,
    String medicineId,
  ) async {
    final query = _db.select(_db.batches)
      ..where(
        (tbl) =>
            tbl.pharmacyId.equals(pharmacyId) &
            tbl.medicineId.equals(medicineId),
      )
      ..orderBy([(tbl) => OrderingTerm.asc(tbl.expiryDate)]);
    return query.get();
  }

  @override
  Future<List<Batche>> getAllBatches(String pharmacyId) async {
    final query = _db.select(_db.batches)
      ..where((tbl) => tbl.pharmacyId.equals(pharmacyId))
      ..orderBy([(tbl) => OrderingTerm.asc(tbl.expiryDate)]);
    return query.get();
  }

  @override
  Future<Map<String, int>> getAvailableStockByMedicine(
    String pharmacyId,
  ) async {
    // One query for the whole pharmacy (Phase E4, finding F-6),
    // applying the exact FEFO availability predicates
    // [getAvailableBatchesFEFO] uses — quantity on hand and not
    // expired on the pharmacy calendar — summed per medicine in
    // storage units (x1000), so callers convert once with
    // ScaledValueConverter.storageToQuantity.
    final query = _db.select(_db.batches)
      ..where(
        (tbl) =>
            tbl.pharmacyId.equals(pharmacyId) &
            tbl.currentQuantity.isBiggerThanValue(0) &
            tbl.expiryDate.isBiggerOrEqualValue(_today),
      );
    final batches = await query.get();
    final result = <String, int>{};
    for (final b in batches) {
      result[b.medicineId] = (result[b.medicineId] ?? 0) + b.currentQuantity;
    }
    return result;
  }

  @override
  Stream<List<Batche>> watchBatchesForMedicine(
    String pharmacyId,
    String medicineId,
  ) {
    final query = _db.select(_db.batches)
      ..where(
        (tbl) =>
            tbl.pharmacyId.equals(pharmacyId) &
            tbl.medicineId.equals(medicineId),
      )
      ..orderBy([(tbl) => OrderingTerm.asc(tbl.expiryDate)]);
    return query.watch();
  }

  @override
  Future<List<Batche>> getExpiringBatches(
    String pharmacyId, {
    int daysThreshold = expiringSoonThresholdDays,
  }) async {
    // Both window bounds live on the pharmacy calendar: the lower
    // bound is pharmacy-today (_today) and the upper bound is that
    // same date plus the threshold in whole calendar days.
    final maxDate = PharmacyTime.expiryDatePlusDays(_today, daysThreshold);
    final query = _db.select(_db.batches)
      ..where(
        (tbl) =>
            tbl.pharmacyId.equals(pharmacyId) &
            tbl.currentQuantity.isBiggerThanValue(0) &
            tbl.expiryDate.isBiggerOrEqualValue(_today) &
            tbl.expiryDate.isSmallerOrEqualValue(maxDate),
      )
      ..orderBy([(tbl) => OrderingTerm.asc(tbl.expiryDate)]);
    return query.get();
  }

  @override
  Future<List<Batche>> getExpiredBatches(String pharmacyId) async {
    final query = _db.select(_db.batches)
      ..where(
        (tbl) =>
            tbl.pharmacyId.equals(pharmacyId) &
            tbl.currentQuantity.isBiggerThanValue(0) &
            tbl.expiryDate.isSmallerThanValue(_today),
      )
      ..orderBy([(tbl) => OrderingTerm.asc(tbl.expiryDate)]);
    return query.get();
  }

  @override
  Future<double> getTotalAvailableStock(
    String pharmacyId,
    String medicineId,
  ) async {
    final availableBatches = await getAvailableBatchesFEFO(
      pharmacyId,
      medicineId,
    );
    // Sum in storage units (x1000), convert once at the end.
    final totalStorage = availableBatches.fold<int>(
      0,
      (sum, b) => sum + b.currentQuantity,
    );
    return ScaledValueConverter.storageToQuantity(totalStorage);
  }

  @override
  Future<Batche?> getById(String id) async {
    final query = _db.select(_db.batches)..where((tbl) => tbl.id.equals(id));
    return query.getSingleOrNull();
  }

  @override
  Future<Batche> insert(BatchesCompanion entry) async {
    return _db.into(_db.batches).insertReturning(entry);
  }

  @override
  Future<bool> updateQuantity(String id, double newQuantity) async {
    final count =
        await (_db.update(
          _db.batches,
        )..where((tbl) => tbl.id.equals(id))).write(
          BatchesCompanion(
            currentQuantity: Value(
              ScaledValueConverter.quantityToStorage(newQuantity),
            ),
            updatedAt: Value(nowMs()),
          ),
        );
    return count > 0;
  }

  /// Rewrites ONLY the expiry-date string (plus the updatedAt stamp)
  /// of an existing batch (Feature B). The companion names no other
  /// column, so quantity, purchase price, medicine, and pharmacy
  /// ownership cannot change through this method; the sole caller is
  /// InventoryService.correctBatchExpiryDate, which audits the change
  /// in the same transaction.
  @override
  Future<bool> updateExpiryDate(String id, String expiryDate) async {
    final count =
        await (_db.update(
          _db.batches,
        )..where((tbl) => tbl.id.equals(id))).write(
          BatchesCompanion(
            expiryDate: Value(expiryDate),
            updatedAt: Value(nowMs()),
          ),
        );
    return count > 0;
  }
}
