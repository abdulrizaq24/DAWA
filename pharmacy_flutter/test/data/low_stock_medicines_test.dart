import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';

/// Regression tests for Phase E2 / finding C-1: low-stock must be
/// computed over USABLE stock only. Expired batches can never be sold
/// (FEFO excludes them), so they must not conceal a shortage.
void main() {
  late AppDatabase db;
  late InventoryDao inventoryDao;

  final pharmacyId = UuidGenerator.v4();
  final otherPharmacyId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final otherCategoryId = UuidGenerator.v4();

  // Expiry strings derived from the same source the DAO uses, so the
  // tests cannot flake across a midnight boundary. Since Phase E3
  // that source is the PHARMACY calendar (PharmacyTime), not the
  // device-local date these helpers originally used — seeding from
  // the device calendar could classify the "today" batch as expired
  // whenever the device zone and the pharmacy zone (default
  // Africa/Khartoum) straddle midnight differently.
  String yesterday() =>
      PharmacyTime.expiryDatePlusDays(PharmacyTime.todayExpiryString(), -1);
  String today() => PharmacyTime.todayExpiryString();
  String tomorrow() =>
      PharmacyTime.expiryDatePlusDays(PharmacyTime.todayExpiryString(), 1);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    inventoryDao = InventoryDao(db);

    for (final (pid, cid) in [
      (pharmacyId, categoryId),
      (otherPharmacyId, otherCategoryId),
    ]) {
      await db
          .into(db.pharmacies)
          .insert(
            PharmaciesCompanion(
              id: drift.Value(pid),
              name: const drift.Value('Test Pharmacy'),
            ),
          );
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion(
              id: drift.Value(cid),
              pharmacyId: drift.Value(pid),
              name: const drift.Value('General'),
            ),
          );
    }
  });

  tearDown(() async {
    await db.close();
  });

  Future<String> addMedicine({
    required double reorderLevel,
    String? pharmacy,
    bool isActive = true,
  }) async {
    final pid = pharmacy ?? pharmacyId;
    final id = UuidGenerator.v4();
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(id),
            pharmacyId: drift.Value(pid),
            categoryId: drift.Value(
              pid == pharmacyId ? categoryId : otherCategoryId,
            ),
            name: drift.Value('Medicine $id'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(100.0),
            ),
            reorderLevel: drift.Value(
              ScaledValueConverter.quantityToStorage(reorderLevel),
            ),
            isActive: drift.Value(isActive),
          ),
        );
    return id;
  }

  Future<void> addBatch({
    required String medicineId,
    required double quantity,
    required String expiryDate,
    String? pharmacy,
  }) async {
    await db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: drift.Value(UuidGenerator.v4()),
            pharmacyId: drift.Value(pharmacy ?? pharmacyId),
            medicineId: drift.Value(medicineId),
            batchNumber: drift.Value('B-${UuidGenerator.v4()}'),
            expiryDate: drift.Value(expiryDate),
            purchasePrice: drift.Value(
              ScaledValueConverter.moneyToStorage(70.0),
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

  Future<List<LowStockMedicine>> lowStock({String? pharmacy}) =>
      inventoryDao.getLowStockMedicines(pharmacy ?? pharmacyId);

  test('entire stock expired -> flagged, usable stock is zero', () async {
    final medId = await addMedicine(reorderLevel: 5);
    await addBatch(medicineId: medId, quantity: 20, expiryDate: yesterday());

    final result = await lowStock();
    expect(result.map((r) => r.medicine.id), contains(medId));
    expect(result.single.currentStock, 0.0);
  });

  test('mixed expired + valid batches -> only valid stock counts', () async {
    final medId = await addMedicine(reorderLevel: 10);
    // 50 expired would alone exceed the threshold under the old
    // behaviour and hide the shortage; only 4 are usable.
    await addBatch(medicineId: medId, quantity: 50, expiryDate: yesterday());
    await addBatch(medicineId: medId, quantity: 4, expiryDate: tomorrow());

    final result = await lowStock();
    expect(result.map((r) => r.medicine.id), contains(medId));
    expect(result.single.currentStock, 4.0);
  });

  test('batch expiring today remains usable for the whole day', () async {
    final medId = await addMedicine(reorderLevel: 5);
    await addBatch(medicineId: medId, quantity: 8, expiryDate: today());

    final result = await lowStock();
    expect(result.map((r) => r.medicine.id), isNot(contains(medId)));
  });

  test('no batches at all -> flagged when reorder level is positive', () async {
    final medId = await addMedicine(reorderLevel: 3);

    final result = await lowStock();
    expect(result.map((r) => r.medicine.id), contains(medId));
    expect(result.single.currentStock, 0.0);
  });

  test('usable stock exactly at the reorder threshold -> flagged', () async {
    final medId = await addMedicine(reorderLevel: 10);
    await addBatch(medicineId: medId, quantity: 10, expiryDate: tomorrow());

    final result = await lowStock();
    expect(result.map((r) => r.medicine.id), contains(medId));
    expect(result.single.currentStock, 10.0);
  });

  test('usable stock just above the threshold -> not flagged', () async {
    final medId = await addMedicine(reorderLevel: 10);
    await addBatch(medicineId: medId, quantity: 11, expiryDate: tomorrow());

    final result = await lowStock();
    expect(result.map((r) => r.medicine.id), isNot(contains(medId)));
  });

  test('pharmacy isolation: other pharmacy stock never leaks in', () async {
    final ownMed = await addMedicine(reorderLevel: 5);
    await addBatch(medicineId: ownMed, quantity: 20, expiryDate: yesterday());

    final foreignMed = await addMedicine(
      reorderLevel: 5,
      pharmacy: otherPharmacyId,
    );
    await addBatch(
      medicineId: foreignMed,
      quantity: 20,
      expiryDate: yesterday(),
      pharmacy: otherPharmacyId,
    );

    final own = await lowStock();
    expect(own.map((r) => r.medicine.id), contains(ownMed));
    expect(own.map((r) => r.medicine.id), isNot(contains(foreignMed)));

    final foreign = await lowStock(pharmacy: otherPharmacyId);
    expect(foreign.map((r) => r.medicine.id), contains(foreignMed));
    expect(foreign.map((r) => r.medicine.id), isNot(contains(ownMed)));
  });

  test('inactive medicine with expired stock is not returned', () async {
    final medId = await addMedicine(reorderLevel: 100, isActive: false);
    await addBatch(medicineId: medId, quantity: 1, expiryDate: yesterday());

    final result = await lowStock();
    expect(result.map((r) => r.medicine.id), isNot(contains(medId)));
  });
}
