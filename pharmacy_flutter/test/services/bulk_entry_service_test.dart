import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/category_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/medicine_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/bulk_entry_service.dart';

/// Native Combined Bulk Entry: validation semantics carried over
/// from the removed file importer (duplicate rules, category
/// match-or-create, exact scaling), one-transaction commit,
/// BD-16 authorization, rollback behaviour, idempotency, and a
/// measured large-session performance case.
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late MedicineDao medicineDao;
  late CategoryDao categoryDao;
  late BatchDao batchDao;
  late BulkEntryService service;

  final pharmacyId = UuidGenerator.v4();
  final otherPharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final inactiveId = UuidGenerator.v4();
  final otherAdminId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    medicineDao = MedicineDao(db);
    categoryDao = CategoryDao(db);
    batchDao = BatchDao(db);
    service = BulkEntryService(
      db,
      authDao,
      medicineDao,
      categoryDao,
      batchDao,
      InventoryDao(db),
      AuditDao(db),
    );

    for (final entry in [
      (pharmacyId, 'Apotek Sehat'),
      (otherPharmacyId, 'Apotek Lain'),
    ]) {
      await authDao.insertPharmacy(
        PharmaciesCompanion(
          id: drift.Value(entry.$1),
          name: drift.Value(entry.$2),
        ),
      );
    }
    final adminRole = await authDao.insertRole(
      RolesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        name: const drift.Value(RoleName.admin),
      ),
    );
    final pharmacistRole = await authDao.insertRole(
      RolesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        name: const drift.Value(RoleName.pharmacist),
      ),
    );
    Future<void> seedUser(
      String id,
      String username,
      String pharmacy,
      Role role, {
      bool active = true,
    }) => authDao.insertUser(
      UsersCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacy),
        roleId: drift.Value(role.id),
        name: drift.Value(username),
        username: drift.Value(username),
        passwordHash: const drift.Value('hash'),
        isActive: drift.Value(active),
      ),
    );
    await seedUser(adminId, 'admin', pharmacyId, adminRole);
    await seedUser(pharmacistId, 'pharmacist', pharmacyId, pharmacistRole);
    await seedUser(
      inactiveId,
      'inactive',
      pharmacyId,
      pharmacistRole,
      active: false,
    );
    await seedUser(otherAdminId, 'other-admin', otherPharmacyId, adminRole);
  });

  tearDown(() async {
    await db.close();
  });

  // ---------------------------------------------------------------------
  // Fixture helpers
  // ---------------------------------------------------------------------

  BulkCategoryRow catRow(String name) => BulkCategoryRow(name: name);

  BulkMedicineRow medRow({
    String name = 'Amoxicillin',
    String strength = '250mg',
    String dosageForm = 'Capsule',
    String baseUnit = 'capsule',
    BulkCategoryRef? category = const SessionCategoryRef(0),
    String reorderLevel = '10',
    String? barcode = '111222333',
    ControlledStatus status = ControlledStatus.otc,
  }) => BulkMedicineRow(
    name: name,
    strength: strength,
    dosageForm: dosageForm,
    baseUnit: baseUnit,
    category: category,
    prescriptionStatus: status,
    reorderLevel: reorderLevel,
    barcode: barcode ?? '',
  );

  /// [totalPurchaseCost] is the TOTAL cost of the batch (C-4.11).
  /// The default (quantity 100, total 1875.00) divides evenly to a
  /// per-unit cost of 18.75 — storage 1875 — so every stored-value
  /// assertion written against the old unit-cost input stays
  /// identical.
  BulkBatchRow batchRow({
    BulkMedicineRef? medicine = const SessionMedicineRef(0),
    String batchNumber = 'B-001',
    String quantity = '100',
    String totalPurchaseCost = '1875.00',
    String expiryDate = '2027-06-30',
  }) => BulkBatchRow(
    medicine: medicine,
    batchNumber: batchNumber,
    quantity: quantity,
    totalPurchaseCost: totalPurchaseCost,
    expiryDate: expiryDate,
  );

  Future<BulkEntryPlan> validate(
    String actor, {
    List<BulkCategoryRow> categories = const [],
    List<BulkMedicineRow> medicines = const [],
    List<BulkBatchRow> batches = const [],
  }) => service.validate(
    actor,
    categories: categories,
    medicines: medicines,
    batches: batches,
  );

  Future<Category> seedCategory(
    String name, {
    bool active = true,
  }) {
    final id = UuidGenerator.v4();
    return categoryDao.insert(
      CategoriesCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacyId),
        name: drift.Value(name),
        isActive: drift.Value(active),
      ),
    );
  }

  Future<Medicine> seedMedicine({
    String name = 'Aspirin',
    String? strength = '100mg',
    String dosageForm = 'Tablet',
    String? barcode = '555000',
    bool active = true,
  }) async {
    final cat = await seedCategory('SeedCat-$name-${UuidGenerator.v4()}');
    final id = UuidGenerator.v4();
    return medicineDao.insert(
      MedicinesCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacyId),
        categoryId: drift.Value(cat.id),
        name: drift.Value(name),
        dosageForm: drift.Value(dosageForm),
        strength: drift.Value(strength),
        baseUnit: const drift.Value('tablet'),
        sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(10)),
        barcode: drift.Value(barcode),
        isActive: drift.Value(active),
      ),
    );
  }

  Future<Batche> seedBatch(
    String medicineId,
    String batchNumber,
    String expiryDate,
  ) {
    final id = UuidGenerator.v4();
    return batchDao.insert(
      BatchesCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: drift.Value(batchNumber),
        expiryDate: drift.Value(expiryDate),
        purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(5)),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(10),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(10),
        ),
        receivedAt: const drift.Value(1),
      ),
    );
  }

  Future<int> medicineCount() async =>
      (await medicineDao.getAll(pharmacyId, activeOnly: false)).length;

  Future<int> categoryCount() async =>
      (await categoryDao.getAll(pharmacyId, activeOnly: false)).length;

  Future<int> batchCount() async => (await db.select(db.batches).get()).length;

  Future<int> auditCount([String? action]) async {
    final rows = await db.select(db.auditLogs).get();
    if (action == null) return rows.length;
    return rows.where((r) => r.action == action).length;
  }

  Future<int> ledgerCount() async =>
      (await db.select(db.inventoryTransactions).get()).length;

  Future<void> addTrigger(String table, String name) {
    return db.customStatement(
      'CREATE TRIGGER $name BEFORE INSERT ON $table '
      "BEGIN SELECT RAISE(ABORT, 'forced failure'); END",
    );
  }

  // ---------------------------------------------------------------------
  // Medicines & categories
  // ---------------------------------------------------------------------

  group('medicines and categories', () {
    test('multiple valid medicine rows commit in one transaction, '
        'with exact scaling and audit payloads', () async {
      final plan = await validate(
        adminId,
        categories: [catRow('Antibiotics')],
        medicines: [
          medRow(),
          medRow(
            name: 'Ibuprofen',
            strength: '200mg',
            dosageForm: 'Tablet',
            baseUnit: 'tablet',
            reorderLevel: '2.5',
            barcode: '999888',
          ),
        ],
      );
      expect(plan.readyMedicines, 2);
      expect(plan.categoriesToCreate, 1);
      expect(plan.committableCount, 3);

      final summary = await service.commit(adminId, plan);
      expect(summary.medicinesCreated, 2);
      expect(summary.categoriesCreated, 1);
      expect(summary.batchesCreated, 0);
      expect(await medicineCount(), 2);
      expect(await categoryCount(), 1);

      final rows = await medicineDao.getAll(pharmacyId, activeOnly: false);
      final amox = rows.map((e) => e.medicine).firstWhere(
        (m) => m.name == 'Amoxicillin',
      );
      // Exact scaling: reorder 10 -> 10000 (x1000). Selling prices
      // are no longer entered (Automatic Selling Price): with no
      // batches in this session both medicines are created at 0,
      // the "awaiting purchase cost and stock" state.
      expect(amox.sellingPrice, 0);
      expect(amox.sellingPriceIsOverride, isFalse);
      expect(amox.reorderLevel, 10000);
      final ibu = rows.map((e) => e.medicine).firstWhere(
        (m) => m.name == 'Ibuprofen',
      );
      expect(ibu.sellingPrice, 0);
      expect(ibu.reorderLevel, 2500);
      expect(ibu.categoryId, amox.categoryId);

      // Audit payloads match the MasterDataService shapes.
      expect(await auditCount('medicine.created'), 2);
      expect(await auditCount('category.created'), 1);
      final medAudit = (await db.select(db.auditLogs).get()).firstWhere(
        (r) => r.action == 'medicine.created',
      );
      final payload =
          jsonDecode(medAudit.newValues!) as Map<String, Object?>;
      expect(payload.keys, containsAll([
        'name',
        'categoryId',
        'prescriptionStatus',
        'sellingPrice',
        'reorderLevel',
        'isActive',
      ]));
    });

    test('invalid required fields are rejected per row; valid rows '
        'still commit', () async {
      final plan = await validate(
        adminId,
        categories: [catRow('Antibiotics')],
        medicines: [
          medRow(name: ''),
          medRow(name: 'NoForm', dosageForm: ''),
          medRow(name: 'Good', barcode: 'g1'),
        ],
      );
      expect(plan.medicines[0].status, BulkRowStatus.invalid);
      expect(
        plan.medicines[0].issues.map((i) => i.code),
        contains('nameMissing'),
      );
      expect(plan.medicines[1].status, BulkRowStatus.invalid);
      expect(
        plan.medicines[1].issues.map((i) => i.code),
        contains('fieldMissing'),
      );
      expect(plan.medicines[2].status, BulkRowStatus.ready);

      final summary = await service.commit(adminId, plan);
      expect(summary.medicinesCreated, 1);
      expect(summary.rejectedRows, 2);
      expect(await medicineCount(), 1);
    });

    test('excess precision is rejected, never silently rounded',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow(reorderLevel: '1.0001')],
        batches: [batchRow(quantity: '1.0001')],
      );
      expect(plan.medicines.single.status, BulkRowStatus.invalid);
      expect(
        plan.medicines.single.issues.map((i) => i.code),
        contains('precisionExceeded'),
      );
      expect(plan.batches.single.status, BulkRowStatus.invalid);
      expect(
        plan.batches.single.issues.map((i) => i.code),
        contains('precisionExceeded'),
      );
    });

    test('duplicate rules: composite alone is a duplicate; a single '
        'signal is a potential duplicate', () async {
      await seedMedicine(); // Aspirin 100mg Tablet, barcode 555000
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [
          // Same name+strength+form, no barcode -> composite duplicate.
          medRow(
            name: 'Aspirin',
            strength: '100mg',
            dosageForm: 'Tablet',
            baseUnit: 'tablet',
            barcode: null,
          ),
          // Same barcode, different composite -> potential.
          medRow(
            name: 'Aspirin',
            strength: '500mg',
            dosageForm: 'Tablet',
            baseUnit: 'tablet',
            barcode: '555000',
          ),
          // Same name only -> potential.
          medRow(
            name: 'Aspirin',
            strength: '50mg',
            dosageForm: 'Capsule',
            baseUnit: 'capsule',
            barcode: null,
          ),
        ],
      );
      expect(plan.medicines[0].status, BulkRowStatus.duplicate);
      expect(plan.medicines[1].status, BulkRowStatus.potentialDuplicate);
      expect(plan.medicines[2].status, BulkRowStatus.potentialDuplicate);

      final summary = await service.commit(adminId, plan);
      expect(summary.medicinesCreated, 0);
      expect(summary.duplicatesSkipped, 1);
      expect(summary.potentialsSkipped, 2);
      expect(await medicineCount(), 1); // only the seed
    });

    test('existing category assignment by id creates no category',
        () async {
      final existing = await seedCategory('Antibiotics');
      final plan = await validate(
        adminId,
        medicines: [
          medRow(category: ExistingCategoryRef(existing.id)),
        ],
      );
      expect(plan.readyMedicines, 1);
      expect(plan.categoriesToCreate, 0);
      expect(plan.matchedCategories, 1);

      final summary = await service.commit(adminId, plan);
      expect(summary.categoriesCreated, 0);
      final meds = await medicineDao.getAll(pharmacyId, activeOnly: false);
      expect(meds.single.medicine.categoryId, existing.id);
    });

    test('medicine referencing an inactive category is invalid',
        () async {
      final inactive = await seedCategory('Old', active: false);
      final plan = await validate(
        adminId,
        medicines: [medRow(category: ExistingCategoryRef(inactive.id))],
      );
      expect(plan.medicines.single.status, BulkRowStatus.invalid);
      expect(
        plan.medicines.single.issues.map((i) => i.code),
        contains('categoryInactive'),
      );
    });

    test('session category matching an existing name creates nothing; '
        'duplicate session names are detected', () async {
      await seedCategory('Antibiotics');
      final plan = await validate(
        adminId,
        categories: [
          catRow(' antibiotics '),
          catRow('Analgesics'),
          catRow('ANALGESICS'),
        ],
        medicines: [
          medRow(category: const SessionCategoryRef(0)),
          medRow(
            name: 'Paracetamol',
            barcode: 'p1',
            category: const SessionCategoryRef(2),
          ),
        ],
      );
      expect(
        plan.categoryRows[0].status,
        BulkCategoryRowStatus.matchedExisting,
      );
      expect(plan.categoryRows[1].status, BulkCategoryRowStatus.toCreate);
      expect(
        plan.categoryRows[2].status,
        BulkCategoryRowStatus.duplicateInSession,
      );
      expect(
        plan.categoryRows[2].issues.map((i) => i.code),
        contains('categoryDuplicate'),
      );
      // The medicine referencing the duplicate session row resolves
      // through the normalized name to the canonical row.
      expect(plan.readyMedicines, 2);
      expect(plan.categoriesToCreate, 1);

      final summary = await service.commit(adminId, plan);
      expect(summary.categoriesCreated, 1);
      expect(await categoryCount(), 2); // seed + Analgesics
    });

    test('medicine referencing an empty session category row is '
        'invalid', () async {
      final plan = await validate(
        adminId,
        categories: [catRow('  ')],
        medicines: [medRow()],
      );
      expect(
        plan.categoryRows.single.status,
        BulkCategoryRowStatus.invalid,
      );
      expect(plan.medicines.single.status, BulkRowStatus.invalid);
      expect(
        plan.medicines.single.issues.map((i) => i.code),
        contains('sessionCategoryInvalid'),
      );
    });
  });

  // ---------------------------------------------------------------------
  // Batches
  // ---------------------------------------------------------------------

  group('batches', () {
    test('multiple batches for one session medicine, with exact '
        'scaling and shared-run ledger rows', () async {
      final plan = await validate(
        adminId,
        categories: [catRow('Antibiotics')],
        medicines: [medRow()],
        batches: [
          batchRow(),
          // Old unit-cost input was 20 at quantity 2.5; the
          // equivalent TOTAL is 50 (unit cost stays 20.00).
          batchRow(batchNumber: 'B-002', quantity: '2.5',
              totalPurchaseCost: '50', expiryDate: '2028-01-31'),
        ],
      );
      expect(plan.readyBatches, 2);

      final summary = await service.commit(adminId, plan);
      expect(summary.batchesCreated, 2);
      final batches = await db.select(db.batches).get();
      expect(batches, hasLength(2));
      final b1 = batches.firstWhere((b) => b.batchNumber == 'B-001');
      expect(b1.receivedQuantity, 100000); // 100 x1000
      expect(b1.currentQuantity, 100000);
      expect(b1.purchasePrice, 1875); // 18.75 x100
      expect(b1.expiryDate, '2027-06-30');

      final ledger = await db.select(db.inventoryTransactions).get();
      expect(ledger, hasLength(2));
      expect(
        ledger.map((l) => l.referenceId).toSet(),
        hasLength(1), // one shared run id
      );
      expect(ledger.first.reason, 'Bulk entry');
      expect(
        ledger.first.transactionType,
        InventoryTransactionType.adjustment,
      );
      expect(ledger.first.referenceType, ReferenceType.other);
    });

    test('batches resolve to existing medicines by id and by '
        'identifier (barcode)', () async {
      final existing = await seedMedicine(); // barcode 555000
      final plan = await validate(
        adminId,
        batches: [
          batchRow(
            medicine: ExistingMedicineRef(existing.id),
            batchNumber: 'E-1',
          ),
          batchRow(
            medicine: const IdentifierMedicineRef('555000'),
            batchNumber: 'E-2',
          ),
          batchRow(
            medicine: const IdentifierMedicineRef('Aspirin'),
            batchNumber: 'E-3',
          ),
        ],
      );
      expect(plan.readyBatches, 3);
      final summary = await service.commit(adminId, plan);
      expect(summary.batchesCreated, 3);
      expect(await batchCount(), 3);
    });

    test('medicine without any batch commits cleanly', () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
      );
      final summary = await service.commit(adminId, plan);
      expect(summary.medicinesCreated, 1);
      expect(summary.batchesCreated, 0);
      expect(await batchCount(), 0);
    });

    test('invalid batch fields are rejected per row', () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [
          batchRow(batchNumber: ''),
          batchRow(quantity: '0'),
          batchRow(totalPurchaseCost: '-1'),
          batchRow(expiryDate: '2026-02-31'),
          batchRow(expiryDate: '30-06-2027'),
        ],
      );
      expect(plan.batches.map((b) => b.status), everyElement(
        BulkRowStatus.invalid,
      ));
      expect(plan.batches[0].issues.map((i) => i.code),
          contains('fieldMissing'));
      expect(plan.batches[1].issues.map((i) => i.code),
          contains('valueNotPositive'));
      expect(plan.batches[2].issues.map((i) => i.code),
          contains('valueNegative'));
      expect(plan.batches[3].issues.map((i) => i.code),
          contains('dateInvalid'));
      expect(plan.batches[4].issues.map((i) => i.code),
          contains('dateInvalid'));
    });

    test('duplicate batch: same expiry skipped, different expiry is a '
        'conflict; identical session rows dedupe', () async {
      final existing = await seedMedicine();
      await seedBatch(existing.id, 'B-001', '2027-06-30');
      final plan = await validate(
        adminId,
        batches: [
          batchRow(
            medicine: ExistingMedicineRef(existing.id),
            batchNumber: 'B-001',
            expiryDate: '2027-06-30',
          ),
          batchRow(
            medicine: ExistingMedicineRef(existing.id),
            batchNumber: 'B-001',
            expiryDate: '2028-06-30',
          ),
          batchRow(
            medicine: ExistingMedicineRef(existing.id),
            batchNumber: 'B-009',
          ),
          batchRow(
            medicine: ExistingMedicineRef(existing.id),
            batchNumber: 'B-009',
          ),
        ],
      );
      expect(plan.batches[0].status, BulkRowStatus.duplicate);
      expect(plan.batches[1].status, BulkRowStatus.invalid);
      expect(
        plan.batches[1].issues.map((i) => i.code),
        contains('batchExpiryConflict'),
      );
      expect(plan.batches[2].status, BulkRowStatus.ready);
      expect(plan.batches[3].status, BulkRowStatus.duplicate);

      final summary = await service.commit(adminId, plan);
      expect(summary.batchesCreated, 1);
      expect(await batchCount(), 2); // seed + B-009
    });

    test('batch referencing an invalid session medicine is invalid; '
        'batch referencing a duplicate session row resolves to the '
        'existing medicine', () async {
      final existing = await seedMedicine(); // Aspirin 100mg Tablet
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [
          medRow(name: ''), // invalid session row 0
          medRow(
            // duplicate of the seed (composite match) — session row 1
            name: 'Aspirin',
            strength: '100mg',
            dosageForm: 'Tablet',
            baseUnit: 'tablet',
            barcode: null,
          ),
        ],
        batches: [
          batchRow(medicine: const SessionMedicineRef(0)),
          batchRow(medicine: const SessionMedicineRef(1)),
        ],
      );
      expect(plan.batches[0].status, BulkRowStatus.invalid);
      expect(
        plan.batches[0].issues.map((i) => i.code),
        contains('sessionMedicineInvalid'),
      );
      expect(plan.batches[1].status, BulkRowStatus.ready);

      final summary = await service.commit(adminId, plan);
      expect(summary.batchesCreated, 1);
      final batches = await db.select(db.batches).get();
      expect(batches.single.medicineId, existing.id);
    });
  });

  // ---------------------------------------------------------------------
  // Total purchase cost conversion (C-4.11)
  // ---------------------------------------------------------------------

  group('total purchase cost', () {
    test('even division: the plan exposes the entered total and the '
        'computed unit cost; commit stores the UNIT cost', () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [
          batchRow(quantity: '100', totalPurchaseCost: '100000.00'),
        ],
      );
      final row = plan.batches.single;
      expect(row.status, BulkRowStatus.ready);
      expect(row.data!.totalPurchaseCost, 100000.00);
      expect(row.data!.unitPurchasePriceStorage, 100000); // 1000.00 x100

      final summary = await service.commit(adminId, plan);
      expect(summary.batchesCreated, 1);
      final batch = (await db.select(db.batches).get()).single;
      expect(batch.purchasePrice, 100000);
    });

    test('non-even division: the stored unit cost is the rounded '
        'value (33.33), visible in the plan', () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow(quantity: '3', totalPurchaseCost: '100.00')],
      );
      final row = plan.batches.single;
      expect(row.status, BulkRowStatus.ready);
      expect(row.data!.unitPurchasePriceStorage, 3333);

      await service.commit(adminId, plan);
      final batch = (await db.select(db.batches).get()).single;
      expect(batch.purchasePrice, 3333);
    });

    test('half-up edge: total 0.05 over quantity 2 gives 0.03',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow(quantity: '2', totalPurchaseCost: '0.05')],
      );
      expect(plan.batches.single.data!.unitPurchasePriceStorage, 3);
    });

    test('zero quantity: invalid and no unit cost is computed',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow(quantity: '0', totalPurchaseCost: '10.00')],
      );
      final row = plan.batches.single;
      expect(row.status, BulkRowStatus.invalid);
      expect(row.data, isNull);
      expect(row.issues.map((i) => i.code), contains('valueNotPositive'));
    });

    test('negative quantity: invalid and no unit cost is computed',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow(quantity: '-5', totalPurchaseCost: '10.00')],
      );
      final row = plan.batches.single;
      expect(row.status, BulkRowStatus.invalid);
      expect(row.data, isNull);
      expect(row.issues.map((i) => i.code), contains('valueNotPositive'));
    });

    test('invalid totals are rejected on the totalPurchaseCost field',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [
          batchRow(batchNumber: 'T-1', totalPurchaseCost: '10.005'),
          batchRow(batchNumber: 'T-2', totalPurchaseCost: 'abc'),
          batchRow(batchNumber: 'T-3', totalPurchaseCost: ''),
        ],
      );
      expect(
        plan.batches.map((b) => b.status),
        everyElement(BulkRowStatus.invalid),
      );
      expect(plan.batches[0].issues.single.field, 'totalPurchaseCost');
      expect(
        plan.batches[0].issues.map((i) => i.code),
        contains('precisionExceeded'),
      );
      expect(
        plan.batches[1].issues.map((i) => i.code),
        contains('numberInvalid'),
      );
      expect(
        plan.batches[2].issues.map((i) => i.code),
        contains('fieldMissing'),
      );
      for (final b in plan.batches) {
        expect(b.data, isNull);
      }
    });

    test('a total-entered batch yields the same selling-price preview '
        'and commit price as the equivalent unit cost', () async {
      // Quantity 200 at total 700.00 -> unit 3.50 -> WAC 3.50 ->
      // selling 3.50 x 1.30 = 4.55 (storage 455) at the default 30%
      // markup: identical to entering unit cost 3.50 directly.
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow(quantity: '200', totalPurchaseCost: '700.00')],
      );
      final preview = plan.pricePreviews.single;
      expect(preview.computation, isNotNull);
      expect(preview.computation!.weightedAverageCostStorage, 350);
      expect(preview.computation!.sellingPriceStorage, 455);

      await service.commit(adminId, plan);
      final medicine =
          (await medicineDao.getAll(pharmacyId)).single.medicine;
      expect(medicine.sellingPrice, 455);
      final batch = (await db.select(db.batches).get()).single;
      expect(batch.purchasePrice, 350);
    });
  });

  // ---------------------------------------------------------------------
  // Authorization (BD-16)
  // ---------------------------------------------------------------------

  group('authorization', () {
    test('admin can create medicines, categories and batches',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow()],
      );
      final summary = await service.commit(adminId, plan);
      expect(summary.medicinesCreated, 1);
      expect(summary.categoriesCreated, 1);
      expect(summary.batchesCreated, 1);
    });

    test('pharmacist can create medicines and categories',
        () async {
      final plan = await validate(
        pharmacistId,
        categories: [catRow('C')],
        medicines: [medRow()],
      );
      final summary = await service.commit(pharmacistId, plan);
      expect(summary.medicinesCreated, 1);
      expect(summary.categoriesCreated, 1);
    });

    test('pharmacist can validate (preview) batch entries but the '
        'commit is rejected with zero writes', () async {
      final existing = await seedMedicine();
      final plan = await validate(
        pharmacistId,
        batches: [
          batchRow(medicine: ExistingMedicineRef(existing.id)),
        ],
      );
      expect(plan.readyBatches, 1); // preview works

      await expectLater(
        service.commit(pharmacistId, plan),
        throwsA(isA<AuthorizationException>()),
      );
      expect(await batchCount(), 0);
      expect(await auditCount(), 0);
      expect(await ledgerCount(), 0);
    });

    test('pharmacist MIXED submission writes nothing at all — no '
        'medicines, categories, batches, audit or ledger rows',
        () async {
      final plan = await validate(
        pharmacistId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow()],
      );
      expect(plan.committableCount, 3);

      await expectLater(
        service.commit(pharmacistId, plan),
        throwsA(isA<AuthorizationException>()),
      );
      expect(await medicineCount(), 0);
      expect(await categoryCount(), 0);
      expect(await batchCount(), 0);
      expect(await auditCount(), 0);
      expect(await ledgerCount(), 0);
    });

    test('a plan from another pharmacy cannot be committed',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
      );
      await expectLater(
        service.commit(otherAdminId, plan),
        throwsA(isA<AuthorizationException>()),
      );
      expect(await medicineCount(), 0);
    });

    test('unknown or inactive actors are rejected at validation',
        () async {
      await expectLater(
        validate(inactiveId, medicines: [medRow()]),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        validate('no-such-user', medicines: [medRow()]),
        throwsA(isA<AuthorizationException>()),
      );
    });
  });

  // ---------------------------------------------------------------------
  // Transactions
  // ---------------------------------------------------------------------

  group('transactions', () {
    test('category insertion failure rolls back medicines too',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
      );
      await addTrigger('categories', 'fail_category_insert');
      await expectLater(service.commit(adminId, plan), throwsA(anything));
      expect(await medicineCount(), 0);
      expect(await categoryCount(), 0);
      expect(await auditCount(), 0);
    });

    test('medicine insertion failure rolls back categories',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
      );
      await addTrigger('medicines', 'fail_medicine_insert');
      await expectLater(service.commit(adminId, plan), throwsA(anything));
      expect(await medicineCount(), 0);
      expect(await categoryCount(), 0);
      expect(await auditCount(), 0);
    });

    test('batch insertion failure rolls back the whole submission',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow()],
      );
      await addTrigger('batches', 'fail_batch_insert');
      await expectLater(service.commit(adminId, plan), throwsA(anything));
      expect(await medicineCount(), 0);
      expect(await categoryCount(), 0);
      expect(await batchCount(), 0);
      expect(await ledgerCount(), 0);
    });

    test('audit insertion failure rolls back the whole submission',
        () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow()],
      );
      await addTrigger('audit_logs', 'fail_audit_insert');
      await expectLater(service.commit(adminId, plan), throwsA(anything));
      expect(await medicineCount(), 0);
      expect(await categoryCount(), 0);
      expect(await batchCount(), 0);
      expect(await ledgerCount(), 0);
    });

    test('double commit is idempotent: the second commit writes '
        'nothing and reports duplicates', () async {
      final plan = await validate(
        adminId,
        categories: [catRow('C')],
        medicines: [medRow()],
        batches: [batchRow()],
      );
      final first = await service.commit(adminId, plan);
      expect(first.medicinesCreated, 1);
      expect(first.batchesCreated, 1);

      final second = await service.commit(adminId, plan);
      expect(second.medicinesCreated, 0);
      expect(second.categoriesCreated, 0);
      expect(second.batchesCreated, 0);
      expect(second.duplicatesSkipped, greaterThanOrEqualTo(1));
      expect(await medicineCount(), 1);
      expect(await categoryCount(), 1);
      expect(await batchCount(), 1);
      expect(await ledgerCount(), 1);
    });
  });

  // ---------------------------------------------------------------------
  // Performance (measured, not claimed)
  // ---------------------------------------------------------------------

  group('performance', () {
    test('large session: 300 medicines + 50 categories + 200 batches '
        'validate and commit', () async {
      final categories = [
        for (var i = 0; i < 50; i++) catRow('Category $i'),
      ];
      final medicines = [
        for (var i = 0; i < 300; i++)
          medRow(
            name: 'Medicine $i',
            strength: '${100 + i}mg',
            barcode: 'BC${100000 + i}',
            category: SessionCategoryRef(i % 50),
          ),
      ];
      final batches = [
        for (var i = 0; i < 200; i++)
          batchRow(
            medicine: SessionMedicineRef(i),
            batchNumber: 'PB-$i',
            quantity: '${10 + i}',
          ),
      ];

      final watch = Stopwatch()..start();
      final plan = await validate(
        adminId,
        categories: categories,
        medicines: medicines,
        batches: batches,
      );
      final validateMs = watch.elapsedMilliseconds;
      expect(plan.readyMedicines, 300);
      expect(plan.categoriesToCreate, 50);
      expect(plan.readyBatches, 200);

      watch.reset();
      final summary = await service.commit(adminId, plan);
      final commitMs = watch.elapsedMilliseconds;
      expect(summary.medicinesCreated, 300);
      expect(summary.categoriesCreated, 50);
      expect(summary.batchesCreated, 200);
      expect(await medicineCount(), 300);
      expect(await categoryCount(), 50);
      expect(await batchCount(), 200);
      debugPrint(
        'BULK ENTRY PERF: validate=${validateMs}ms commit=${commitMs}ms '
        '(300 medicines, 50 categories, 200 batches, in-memory db)',
      );
    });
  });
}
