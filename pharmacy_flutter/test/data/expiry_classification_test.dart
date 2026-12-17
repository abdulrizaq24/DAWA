import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';

/// Phase E3 (decision on finding C-6): every DAO expiry partition —
/// FEFO availability, expiring window, expired list, and the E2
/// low-stock usability sum — must read "today" from the SAME source:
/// the pharmacy's configured timezone.
///
/// The config zone here (Pacific/Kiritimati, UTC+14) is deliberately
/// far from any plausible device zone, and all seeded expiry strings
/// are derived from PharmacyTime itself, so the partition assertions
/// hold regardless of the machine's clock. The pure-function tests in
/// pharmacy_time_expiry_test.dart pin the zone behaviour itself with
/// fixed instants.
void main() {
  const pharmacyId = 'ph-expiry-dao';
  const categoryId = 'cat-expiry-dao';

  late AppDatabase db;
  late BatchDao batchDao;
  late InventoryDao inventoryDao;

  String plusDays(int days) =>
      PharmacyTime.expiryDatePlusDays(PharmacyTime.todayExpiryString(), days);

  Future<String> addMedicine({
    required String id,
    required double reorderLevel,
  }) async {
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: const drift.Value(categoryId),
            name: drift.Value('Medicine $id'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(100),
            ),
            reorderLevel: drift.Value(
              ScaledValueConverter.quantityToStorage(reorderLevel),
            ),
          ),
        );
    return id;
  }

  Future<String> addBatch({
    required String medicineId,
    required String batchNumber,
    required double quantity,
    required String expiryDate,
  }) async {
    final id = UuidGenerator.v4();
    await db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: drift.Value(medicineId),
            batchNumber: drift.Value(batchNumber),
            expiryDate: drift.Value(expiryDate),
            purchasePrice: drift.Value(
              ScaledValueConverter.moneyToStorage(70),
            ),
            receivedQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(quantity),
            ),
            currentQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(quantity),
            ),
          ),
        );
    return id;
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    batchDao = BatchDao(db);
    inventoryDao = InventoryDao(db);

    // The pharmacy row carries the configured zone; applying it is
    // what makes PharmacyTime read Kiritimati as "here".
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('Expiry DAO Pharmacy'),
            timezone: drift.Value('Pacific/Kiritimati'),
          ),
        );
    final row = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(row);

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

  test(
    'FEFO / expiring / expired partitions all follow pharmacy-today',
    () async {
      final medId = await addMedicine(id: 'med-partition', reorderLevel: 5);
      final expiredId = await addBatch(
        medicineId: medId,
        batchNumber: 'B-YESTERDAY',
        quantity: 10,
        expiryDate: plusDays(-1),
      );
      await addBatch(
        medicineId: medId,
        batchNumber: 'B-TODAY',
        quantity: 10,
        expiryDate: plusDays(0),
      );
      await addBatch(
        medicineId: medId,
        batchNumber: 'B-PLUS60',
        quantity: 10,
        expiryDate: plusDays(60),
      );
      await addBatch(
        medicineId: medId,
        batchNumber: 'B-PLUS61',
        quantity: 10,
        expiryDate: plusDays(61),
      );

      final fefo = await batchDao.getAvailableBatchesFEFO(pharmacyId, medId);
      expect(
        fefo.map((b) => b.batchNumber),
        ['B-TODAY', 'B-PLUS60', 'B-PLUS61'],
        reason:
            'a batch expiring on the pharmacy date is sellable for '
            'its whole day; yesterday\'s is not',
      );

      final expiring = await batchDao.getExpiringBatches(pharmacyId);
      expect(
        expiring.map((b) => b.batchNumber),
        ['B-TODAY', 'B-PLUS60'],
        reason:
            'the expiring window is pharmacy-today .. pharmacy-today '
            '+ 60 inclusive on both bounds',
      );

      final expired = await batchDao.getExpiredBatches(pharmacyId);
      expect(expired.map((b) => b.id), [expiredId]);
      expect(expired.single.batchNumber, 'B-YESTERDAY');

      // The stored expiry string is a calendar date: reading it back
      // after every partition query must return it byte-identical —
      // classification never rewrites stored dates.
      final stored = await batchDao.getById(expiredId);
      expect(stored!.expiryDate, plusDays(-1));
    },
  );

  test(
    'getTotalAvailableStock counts only pharmacy-calendar-usable '
    'batches',
    () async {
      final medId = await addMedicine(id: 'med-stock', reorderLevel: 5);
      await addBatch(
        medicineId: medId,
        batchNumber: 'B-OLD',
        quantity: 40,
        expiryDate: plusDays(-3),
      );
      await addBatch(
        medicineId: medId,
        batchNumber: 'B-NEW',
        quantity: 6,
        expiryDate: plusDays(10),
      );

      expect(await batchDao.getTotalAvailableStock(pharmacyId, medId), 6.0);
    },
  );

  test(
    'low-stock (E2) reads the same pharmacy calendar: a medicine '
    'whose only stock expired on the pharmacy calendar is flagged',
    () async {
      final deadId = await addMedicine(id: 'med-dead', reorderLevel: 5);
      await addBatch(
        medicineId: deadId,
        batchNumber: 'B-DEAD',
        quantity: 100,
        expiryDate: plusDays(-1),
      );
      final aliveId = await addMedicine(id: 'med-alive', reorderLevel: 5);
      await addBatch(
        medicineId: aliveId,
        batchNumber: 'B-ALIVE',
        quantity: 30,
        expiryDate: plusDays(0), // expires pharmacy-today: still usable
      );

      final low = await inventoryDao.getLowStockMedicines(pharmacyId);
      final byId = {for (final r in low) r.medicine.id: r};
      expect(byId.keys, contains(deadId));
      expect(byId[deadId]!.currentStock, 0.0);
      expect(
        byId.keys,
        isNot(contains(aliveId)),
        reason:
            'stock expiring today counts as usable, so 30 usable '
            'units stay above the reorder level of 5',
      );
    },
  );
}
