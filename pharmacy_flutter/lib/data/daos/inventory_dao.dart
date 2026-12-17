import 'package:drift/drift.dart';

import '../../core/utils/pharmacy_time.dart';
import '../../core/utils/scaled_values.dart';
import '../database/database.dart';

class LowStockMedicine {
  final Medicine medicine;

  /// Usable stock on hand: the summed quantity of the medicine's
  /// non-expired batches (expiry date today or later — the same
  /// usability semantics FEFO applies when selling). Expired stock is
  /// NOT counted: it can never be sold, so it must not conceal a
  /// shortage (Phase E2, finding C-1).
  final double currentStock;

  const LowStockMedicine({required this.medicine, required this.currentStock});
}

class InventoryTransactionWithDetails {
  final InventoryTransaction transaction;
  final Medicine medicine;
  final Batche batch;
  final User? createdBy;

  const InventoryTransactionWithDetails({
    required this.transaction,
    required this.medicine,
    required this.batch,
    required this.createdBy,
  });
}

abstract class IInventoryDao {
  Future<InventoryTransaction> recordTransaction(
    InventoryTransactionsCompanion entry,
  );
  Future<List<InventoryTransactionWithDetails>> getTransactions(
    String pharmacyId, {
    String? medicineId,
    int limit = 50,
  });
  Future<List<LowStockMedicine>> getLowStockMedicines(String pharmacyId);
}

class InventoryDao implements IInventoryDao {
  final AppDatabase _db;

  const InventoryDao(this._db);

  @override
  Future<InventoryTransaction> recordTransaction(
    InventoryTransactionsCompanion entry,
  ) async {
    return _db.into(_db.inventoryTransactions).insertReturning(entry);
  }

  @override
  Future<List<InventoryTransactionWithDetails>> getTransactions(
    String pharmacyId, {
    String? medicineId,
    int limit = 50,
  }) async {
    final query = _db.select(_db.inventoryTransactions).join([
      innerJoin(
        _db.medicines,
        _db.medicines.id.equalsExp(_db.inventoryTransactions.medicineId),
      ),
      innerJoin(
        _db.batches,
        _db.batches.id.equalsExp(_db.inventoryTransactions.batchId),
      ),
      // leftOuterJoin: transactions whose creator no longer resolves
      // (deleted user / system adjustment) must still appear in history.
      leftOuterJoin(
        _db.users,
        _db.users.id.equalsExp(_db.inventoryTransactions.createdById),
      ),
    ])..where(_db.inventoryTransactions.pharmacyId.equals(pharmacyId));

    if (medicineId != null && medicineId.isNotEmpty) {
      query.where(_db.inventoryTransactions.medicineId.equals(medicineId));
    }

    query
      ..orderBy([OrderingTerm.desc(_db.inventoryTransactions.createdAt)])
      ..limit(limit);

    final rows = await query.get();
    return rows.map((row) {
      return InventoryTransactionWithDetails(
        transaction: row.readTable(_db.inventoryTransactions),
        medicine: row.readTable(_db.medicines),
        batch: row.readTable(_db.batches),
        createdBy: row.readTableOrNull(_db.users),
      );
    }).toList();
  }

  @override
  Future<List<LowStockMedicine>> getLowStockMedicines(String pharmacyId) async {
    final medicines =
        await (_db.select(_db.medicines)..where(
              (tbl) =>
                  tbl.pharmacyId.equals(pharmacyId) & tbl.isActive.equals(true),
            ))
            .get();

    // Usability boundary, identical to FEFO (BatchDao): a batch is
    // usable while its expiry date is today or later ON THE PHARMACY
    // CALENDAR (Phase E3, finding C-6). Expiry dates are canonical
    // yyyy-MM-dd TEXT, so string comparison is chronological.
    final today = PharmacyTime.todayExpiryString();

    final result = <LowStockMedicine>[];
    for (final med in medicines) {
      final batches =
          await (_db.select(_db.batches)..where(
                (tbl) =>
                    tbl.pharmacyId.equals(pharmacyId) &
                    tbl.medicineId.equals(med.id) &
                    tbl.currentQuantity.isBiggerThanValue(0) &
                    tbl.expiryDate.isBiggerOrEqualValue(today),
              ))
              .get();

      // Compare in storage units (both x1000), expose domain doubles.
      // Only usable (non-expired) batches are summed, so expired stock
      // cannot push a medicine above its reorder level (finding C-1).
      final totalStockStorage = batches.fold<int>(
        0,
        (sum, b) => sum + b.currentQuantity,
      );

      if (totalStockStorage <= med.reorderLevel) {
        result.add(
          LowStockMedicine(
            medicine: med,
            currentStock: ScaledValueConverter.storageToQuantity(
              totalStockStorage,
            ),
          ),
        );
      }
    }

    return result;
  }
}
