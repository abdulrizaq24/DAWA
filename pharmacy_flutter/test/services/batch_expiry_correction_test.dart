import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/inventory_service.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';
import '../support/sales_pin_test_helper.dart';

/// Feature B: Admin-only batch expiry-date correction through
/// InventoryService.correctBatchExpiryDate — permission enforcement,
/// strict validation, single-transaction update + audit, rollback on
/// audit failure, and expiry classification following the corrected
/// stored string (the C2 test list).
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late BatchDao batchDao;
  late InventoryService service;
  late SaleService saleService;

  const pharmacyId = 'ph-main';
  const otherPharmacyId = 'ph-other';
  const adminId = 'user-admin';
  const pharmacistId = 'user-pharm';
  const inactiveAdminId = 'user-inactive-admin';
  const otherAdminId = 'user-other-admin';
  const categoryId = 'cat-1';
  const medicineId = 'med-1';

  String plusDays(int days) =>
      PharmacyTime.expiryDatePlusDays(PharmacyTime.todayExpiryString(), days);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    batchDao = BatchDao(db);
    service = InventoryService(db, batchDao, InventoryDao(db));
    saleService = SaleService(db, SaleDao(db), batchDao, InventoryDao(db));

    for (final entry in [(pharmacyId, 'Main Pharmacy'), (otherPharmacyId, 'Other Pharmacy')]) {
      await authDao.insertPharmacy(
        PharmaciesCompanion(
          id: drift.Value(entry.$1),
          name: drift.Value(entry.$2),
          timezone: const drift.Value('Africa/Khartoum'),
        ),
      );
    }
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);

    final adminRole = await authDao.insertRole(
      RolesCompanion(
        id: const drift.Value('role-admin'),
        name: const drift.Value(RoleName.admin),
      ),
    );
    final pharmacistRole = await authDao.insertRole(
      RolesCompanion(
        id: const drift.Value('role-pharm'),
        name: const drift.Value(RoleName.pharmacist),
      ),
    );
    Future<void> seedUser(
      String id,
      String pharmacy,
      Role role, {
      bool active = true,
    }) => authDao.insertUser(
      UsersCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacy),
        roleId: drift.Value(role.id),
        name: drift.Value(id),
        username: drift.Value(id),
        passwordHash: const drift.Value('hash'),
        isActive: drift.Value(active),
      ),
    );
    await seedUser(adminId, pharmacyId, adminRole);
    await seedUser(pharmacistId, pharmacyId, pharmacistRole);
    await seedUser(inactiveAdminId, pharmacyId, adminRole, active: false);
    await seedUser(otherAdminId, otherPharmacyId, adminRole);

    // Feature D: the selling user authorizes sales with a PIN.
    // Direct hash write: this fixture asserts on total audit
    // row counts, so its audit baseline must stay empty.
    await SalesPinTestHelper.setPinDirect(db, adminId);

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
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: const drift.Value(medicineId),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: const drift.Value(categoryId),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(100),
            ),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  // ---------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------

  Future<Batche> seedBatch({
    required String id,
    String pharmacy = pharmacyId,
    String batchNumber = 'B-001',
    required String expiryDate,
    double quantity = 50,
    double purchasePrice = 50,
  }) async {
    await batchDao.insert(
      BatchesCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacy),
        medicineId: const drift.Value(medicineId),
        batchNumber: drift.Value(batchNumber),
        expiryDate: drift.Value(expiryDate),
        purchasePrice: drift.Value(
          ScaledValueConverter.moneyToStorage(purchasePrice),
        ),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(quantity),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(quantity),
        ),
      ),
    );
    return (await batchDao.getById(id))!;
  }

  Future<void> correct({
    String pharmacy = pharmacyId,
    required String batchId,
    required String newExpiryDate,
    String reason = 'Supplier label misprint',
    String user = adminId,
  }) => service.correctBatchExpiryDate(
    pharmacyId: pharmacy,
    batchId: batchId,
    newExpiryDate: newExpiryDate,
    reason: reason,
    userId: user,
  );

  Future<List<AuditLog>> correctionAudits() =>
      (db.select(db.auditLogs)
            ..where((t) => t.action.equals('batch.expiry_corrected')))
          .get();

  Future<int> auditCount() async => (await db.select(db.auditLogs).get()).length;

  // ---------------------------------------------------------------------
  // Success path + audit
  // ---------------------------------------------------------------------

  test('admin corrects the expiry date; audit carries the exact payload', () async {
    final previous = plusDays(180);
    final next = plusDays(365);
    await seedBatch(id: 'batch-1', expiryDate: previous);

    await correct(
      batchId: 'batch-1',
      newExpiryDate: next,
      reason: '  Supplier label misprint  ',
    );

    final batch = await batchDao.getById('batch-1');
    expect(batch!.expiryDate, next);

    final rows = await correctionAudits();
    expect(rows, hasLength(1));
    final row = rows.single;
    expect(row.pharmacyId, pharmacyId);
    expect(row.actorId, adminId);
    expect(row.entityType, 'batch');
    expect(row.entityId, 'batch-1');

    final payload = jsonDecode(row.newValues!) as Map<String, Object?>;
    expect(payload.keys.toSet(), {
      'medicineId',
      'previousExpiryDate',
      'newExpiryDate',
      'reason',
    });
    expect(payload['medicineId'], medicineId);
    expect(payload['previousExpiryDate'], previous);
    expect(payload['newExpiryDate'], next);
    // The stored reason is the trimmed staff text.
    expect(payload['reason'], 'Supplier label misprint');
  });

  test('only the expiry column changes on the batch row', () async {
    await seedBatch(
      id: 'batch-1',
      expiryDate: plusDays(180),
      quantity: 42,
      purchasePrice: 73.25,
    );
    final before = (await batchDao.getById('batch-1'))!;

    await correct(batchId: 'batch-1', newExpiryDate: plusDays(200));

    final after = (await batchDao.getById('batch-1'))!;
    expect(after.expiryDate, plusDays(200));
    expect(after.updatedAt, greaterThanOrEqualTo(before.updatedAt));
    final beforeMap = before.toJson()..remove('expiryDate')..remove('updatedAt');
    final afterMap = after.toJson()..remove('expiryDate')..remove('updatedAt');
    expect(afterMap, beforeMap);
    // The two quantities and the price, called out explicitly (C2).
    expect(after.currentQuantity, before.currentQuantity);
    expect(after.receivedQuantity, before.receivedQuantity);
    expect(after.purchasePrice, before.purchasePrice);
  });

  // ---------------------------------------------------------------------
  // Validation + authorization (all rejected before any write)
  // ---------------------------------------------------------------------

  test('missing correction reason is rejected with zero writes', () async {
    await seedBatch(id: 'batch-1', expiryDate: plusDays(180));

    for (final reason in ['', '   ']) {
      await expectLater(
        correct(
          batchId: 'batch-1',
          newExpiryDate: plusDays(365),
          reason: reason,
        ),
        throwsA(isA<BusinessLogicException>()),
      );
    }
    expect((await batchDao.getById('batch-1'))!.expiryDate, plusDays(180));
    expect(await auditCount(), 0);
  });

  test('invalid expiry dates are rejected with zero writes', () async {
    await seedBatch(id: 'batch-1', expiryDate: plusDays(180));

    for (final bad in ['2026-02-31', '31/12/2026', '2026-2-03', 'not-a-date', '']) {
      await expectLater(
        correct(batchId: 'batch-1', newExpiryDate: bad),
        throwsA(isA<ValidationException>()),
        reason: bad,
      );
    }
    expect((await batchDao.getById('batch-1'))!.expiryDate, plusDays(180));
    expect(await auditCount(), 0);
  });

  test('nonexistent batch is NotFound', () async {
    await expectLater(
      correct(batchId: 'no-such-batch', newExpiryDate: plusDays(365)),
      throwsA(isA<NotFoundException>()),
    );
    expect(await auditCount(), 0);
  });

  test('cross-pharmacy batch is NotFound, indistinguishable from missing', () async {
    await seedBatch(
      id: 'batch-other',
      pharmacy: otherPharmacyId,
      expiryDate: plusDays(180),
    );
    await seedBatch(id: 'batch-1', expiryDate: plusDays(180));

    // This pharmacy's admin reaching for the other pharmacy's batch.
    await expectLater(
      correct(batchId: 'batch-other', newExpiryDate: plusDays(365)),
      throwsA(isA<NotFoundException>()),
    );
    // The other pharmacy's admin reaching for this pharmacy's batch.
    await expectLater(
      correct(
        pharmacy: otherPharmacyId,
        batchId: 'batch-1',
        newExpiryDate: plusDays(365),
        user: otherAdminId,
      ),
      throwsA(isA<NotFoundException>()),
    );
    expect((await batchDao.getById('batch-other'))!.expiryDate, plusDays(180));
    expect((await batchDao.getById('batch-1'))!.expiryDate, plusDays(180));
    expect(await auditCount(), 0);
  });

  test('pharmacist and inactive actors are rejected with zero writes', () async {
    await seedBatch(id: 'batch-1', expiryDate: plusDays(180));

    await expectLater(
      correct(
        batchId: 'batch-1',
        newExpiryDate: plusDays(365),
        user: pharmacistId,
      ),
      throwsA(isA<AuthorizationException>()),
    );
    await expectLater(
      correct(
        batchId: 'batch-1',
        newExpiryDate: plusDays(365),
        user: inactiveAdminId,
      ),
      throwsA(isA<AuthorizationException>()),
    );
    await expectLater(
      correct(
        batchId: 'batch-1',
        newExpiryDate: plusDays(365),
        user: 'no-such-user',
      ),
      throwsA(isA<AuthorizationException>()),
    );
    expect((await batchDao.getById('batch-1'))!.expiryDate, plusDays(180));
    expect(await auditCount(), 0);
  });

  test('same-date correction is rejected as a validation error', () async {
    await seedBatch(id: 'batch-1', expiryDate: plusDays(180));

    await expectLater(
      correct(batchId: 'batch-1', newExpiryDate: plusDays(180)),
      throwsA(isA<ValidationException>()),
    );
    expect((await batchDao.getById('batch-1'))!.expiryDate, plusDays(180));
    expect(await auditCount(), 0);
  });

  // ---------------------------------------------------------------------
  // Atomicity
  // ---------------------------------------------------------------------

  test('audit insert failure rolls back the date change', () async {
    await seedBatch(id: 'batch-1', expiryDate: plusDays(180));

    // A BEFORE INSERT trigger that aborts exactly the correction
    // insert: the audit write itself is the failure (Phase F pattern).
    await db.customStatement('''
      CREATE TRIGGER fail_expiry_audit_insert
      BEFORE INSERT ON audit_logs
      WHEN NEW.action = 'batch.expiry_corrected'
      BEGIN
        SELECT RAISE(ABORT, 'injected audit insert failure');
      END;
    ''');

    await expectLater(
      correct(batchId: 'batch-1', newExpiryDate: plusDays(365)),
      throwsA(isA<Exception>()),
    );
    // The date change rolled back with the failed audit insert.
    expect((await batchDao.getById('batch-1'))!.expiryDate, plusDays(180));
    expect(await auditCount(), 0);

    // Removing the injected failure lets the SAME correction commit
    // with exactly one event — proving the trigger was the sole
    // cause of the rollback.
    await db.customStatement('DROP TRIGGER fail_expiry_audit_insert');
    await correct(batchId: 'batch-1', newExpiryDate: plusDays(365));
    expect((await batchDao.getById('batch-1'))!.expiryDate, plusDays(365));
    expect(await correctionAudits(), hasLength(1));
  });

  // ---------------------------------------------------------------------
  // Classification follows the corrected string
  // ---------------------------------------------------------------------

  test('correction to an earlier date succeeds and the batch classifies expired', () async {
    final earlier = plusDays(-10);
    await seedBatch(id: 'batch-1', expiryDate: plusDays(180));

    await correct(batchId: 'batch-1', newExpiryDate: earlier);

    expect(
      PharmacyTime.classifyExpiry(earlier),
      BatchExpiryClass.expired,
    );
    final expired = await batchDao.getExpiredBatches(pharmacyId);
    expect(expired.map((b) => b.id), contains('batch-1'));
    final viaService = await service.getExpiredBatches(pharmacyId);
    expect(viaService.map((b) => b.id), contains('batch-1'));
  });

  test('expired batch corrected forward leaves the expired set', () async {
    await seedBatch(id: 'batch-1', expiryDate: plusDays(-30));
    expect(
      (await batchDao.getExpiredBatches(pharmacyId)).map((b) => b.id),
      contains('batch-1'),
    );

    final next = plusDays(365);
    await correct(batchId: 'batch-1', newExpiryDate: next);

    expect(
      PharmacyTime.classifyExpiry(next),
      BatchExpiryClass.healthy,
    );
    expect(
      (await batchDao.getExpiredBatches(pharmacyId)).map((b) => b.id),
      isNot(contains('batch-1')),
    );
    expect(
      (await service.getExpiredBatches(pharmacyId)).map((b) => b.id),
      isNot(contains('batch-1')),
    );
    expect(
      (await batchDao.getExpiringBatches(pharmacyId)).map((b) => b.id),
      isNot(contains('batch-1')),
    );
  });

  // ---------------------------------------------------------------------
  // History preservation
  // ---------------------------------------------------------------------

  test('sales history and stock are untouched by a correction', () async {
    await seedBatch(id: 'batch-1', expiryDate: plusDays(180), quantity: 50);

    await saleService.createSale(
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      items: const [
        SaleCartItemInput(
          medicineId: medicineId,
          medicineName: 'Paracetamol 500mg',
          quantity: 5,
          unitPrice: 100,
        ),
      ],
      payment: const SalePaymentInput(
        method: PaymentMethod.cash,
        amount: 500,
      ),
    );

    Future<List<String>> salesDump() async {
      final sales = await db.select(db.sales).get();
      final items = await db.select(db.saleItems).get();
      final allocations = await db.select(db.saleItemBatches).get();
      final payments = await db.select(db.payments).get();
      return [
        for (final r in sales) jsonEncode(r.toJson()),
        for (final r in items) jsonEncode(r.toJson()),
        for (final r in allocations) jsonEncode(r.toJson()),
        for (final r in payments) jsonEncode(r.toJson()),
      ];
    }

    final before = await salesDump();
    expect(before, isNotEmpty);
    // The sale FEFO-deducted 5 from the batch.
    expect(
      (await batchDao.getById('batch-1'))!.currentQuantity,
      ScaledValueConverter.quantityToStorage(45),
    );

    await correct(batchId: 'batch-1', newExpiryDate: plusDays(90));

    expect(await salesDump(), before);
    // The correction did not restore or alter the deducted quantity.
    expect(
      (await batchDao.getById('batch-1'))!.currentQuantity,
      ScaledValueConverter.quantityToStorage(45),
    );
  });
}
