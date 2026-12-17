import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/storage_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/patient_dao.dart';
import 'package:pharmacy_flutter/data/daos/prescription_dao.dart';
import 'package:pharmacy_flutter/data/daos/purchase_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/daos/supplier_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/prescription_service.dart';
import '../support/sales_pin_test_helper.dart';
import 'package:pharmacy_flutter/services/purchase_service.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';

/// Milestone 1, Item 4: prescription and purchase-order cancellation.
///
/// Cancellation closes only the remaining balance (via the terminal
/// status), never reverses completed dispensing/receiving, is authorized
/// in the service layer, requires a reason, and writes its audit row in
/// the SAME transaction as the status change. Concurrency cases rely on
/// Drift's per-database transaction serialization: both operations
/// re-read and validate status inside their transactions, so exactly one
/// of a racing pair can win.
void main() {
  late AppDatabase db;
  late PrescriptionDao prescriptionDao;
  late PurchaseDao purchaseDao;
  late PatientDao patientDao;
  late SaleDao saleDao;
  late BatchDao batchDao;
  late InventoryDao inventoryDao;
  late SupplierDao supplierDao;
  late AuthDao authDao;
  late SaleService saleService;
  late PrescriptionService prescriptionService;
  late PurchaseService purchaseService;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final patientId = UuidGenerator.v4();
  final supplierId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    prescriptionDao = PrescriptionDao(db);
    purchaseDao = PurchaseDao(db);
    patientDao = PatientDao(db);
    saleDao = SaleDao(db);
    batchDao = BatchDao(db);
    inventoryDao = InventoryDao(db);
    supplierDao = SupplierDao(db);
    authDao = AuthDao(db);

    saleService = SaleService(db, saleDao, batchDao, inventoryDao);
    prescriptionService = PrescriptionService(
      db,
      prescriptionDao,
      saleService,
    );
    purchaseService = PurchaseService(
      db,
      purchaseDao,
      batchDao,
      inventoryDao,
    );

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Apotek Sehat'),
      ),
    );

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

    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(adminId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(adminRole.id),
        name: const drift.Value('Admin Apotek'),
        username: const drift.Value('admin'),
        passwordHash: const drift.Value('hash'),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(pharmacistId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(pharmacistRole.id),
        name: const drift.Value('Apoteker Jaga'),
        username: const drift.Value('pharmacist'),
        passwordHash: const drift.Value('hash'),
      ),
    );

    // Feature D: the dispensing user authorizes with a PIN.
    await SalesPinTestHelper.setPin(db, pharmacistId);

    await patientDao.insert(
      PatientsCompanion(
        id: drift.Value(patientId),
        pharmacyId: drift.Value(pharmacyId),
        patientNumber: const drift.Value('RM-001'),
        firstName: const drift.Value('Ahmad'),
        lastName: const drift.Value('Subarjo'),
      ),
    );

    await supplierDao.insert(
      SuppliersCompanion(
        id: drift.Value(supplierId),
        pharmacyId: drift.Value(pharmacyId),
        name: const drift.Value('PT Kimia Farma Trading'),
      ),
    );

    await db.into(db.categories).insert(
      CategoriesCompanion(
        id: drift.Value(categoryId),
        pharmacyId: drift.Value(pharmacyId),
        name: const drift.Value('Antihipertensi'),
      ),
    );

    await db.into(db.medicines).insert(
      MedicinesCompanion(
        id: drift.Value(medicineId),
        pharmacyId: drift.Value(pharmacyId),
        categoryId: drift.Value(categoryId),
        name: const drift.Value('Amlodipine 10mg'),
        dosageForm: const drift.Value('Tablet'),
        baseUnit: const drift.Value('Strip'),
        sellingPrice: drift.Value(
          ScaledValueConverter.moneyToStorage(25000.0),
        ),
      ),
    );

    // Initial dispensing stock: 50 units.
    await batchDao.insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: const drift.Value('AML-001'),
        expiryDate: drift.Value(
          dateToExpiryString(DateTime.now().add(const Duration(days: 180))),
        ),
        purchasePrice: drift.Value(
          ScaledValueConverter.moneyToStorage(18000.0),
        ),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(50.0),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(50.0),
        ),
      ),
    );
  });

  tearDown(() async {
    await db.close();
  });

  // ---------- helpers ----------

  Future<PrescriptionWithDetails> createRx(double qty) {
    return prescriptionService.createPrescription(
      pharmacyId: pharmacyId,
      patientId: patientId,
      createdById: pharmacistId,
      prescriberName: 'dr. Budi Santoso, Sp.JP',
      prescriptionDate: DateTime.now(),
      items: [
        CreatePrescriptionItemInput(
          medicineId: medicineId,
          quantityPrescribed: qty,
          directions: '1x1 malam hari',
        ),
      ],
    );
  }

  Future<void> dispense(PrescriptionWithDetails rx, double qty) {
    return prescriptionService.dispensePrescription(
      prescriptionId: rx.prescription.id,
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      itemsToDispense: [
        DispenseItemInput(
          prescriptionItemId: rx.items.first.item.id,
          quantityToDispense: qty,
        ),
      ],
      payment: SalePaymentInput(
        method: PaymentMethod.cash,
        amount: qty * 25000.0,
      ),
    );
  }

  Future<PurchaseWithDetails> createPo(double qty) {
    return purchaseService.createPurchaseOrder(
      pharmacyId: pharmacyId,
      supplierId: supplierId,
      createdById: adminId,
      items: [
        CreatePurchaseItemInput(
          medicineId: medicineId,
          orderedQuantity: qty,
          unitCost: 18000.0,
        ),
      ],
    );
  }

  Future<void> receive(
    PurchaseWithDetails po,
    double qty, {
    String batchNumber = 'PO-BATCH-1',
  }) {
    return purchaseService.receiveGoods(
      purchaseId: po.purchase.id,
      pharmacyId: pharmacyId,
      receiptNumber: 'SJ-${po.purchase.purchaseNumber}',
      receivedById: adminId,
      items: [
        ReceiveItemInput(
          purchaseItemId: po.items.first.item.id,
          medicineId: medicineId,
          batchNumber: batchNumber,
          expiryDate: DateTime.now().add(const Duration(days: 365)),
          quantityReceived: qty,
          unitCost: 18000.0,
        ),
      ],
    );
  }

  Future<List<AuditLog>> auditRowsFor(String entityId) {
    return (db.select(db.auditLogs)
          ..where((t) => t.entityId.equals(entityId)))
        .get();
  }

  Map<String, dynamic> auditValues(AuditLog row) =>
      jsonDecode(row.newValues!) as Map<String, dynamic>;

  Future<int> salesCount() async => (await db.select(db.sales).get()).length;

  Future<double> receivedTotal(String purchaseId) async {
    final rows = await purchaseDao.getReceiptItemsForPurchase(purchaseId);
    var total = 0.0;
    for (final r in rows) {
      total += ScaledValueConverter.storageToQuantity(r.quantityReceived);
    }
    return total;
  }

  Future<double> stock() =>
      batchDao.getTotalAvailableStock(pharmacyId, medicineId);

  // ---------- prescription cancellation ----------

  group('Prescription cancellation', () {
    test('Admin cancels a pending prescription; audit row is correct', () async {
      final rx = await createRx(10.0);

      await prescriptionService.cancelPrescription(
        prescriptionId: rx.prescription.id,
        cancelledById: adminId,
        reason: '  Patient moved to another pharmacy  ',
      );

      final after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.cancelled);
      expect(
        ScaledValueConverter.storageToQuantity(
          after.items.first.item.quantityDispensed,
        ),
        0.0,
      );
      expect(await stock(), 50.0);
      expect(await salesCount(), 0);

      final rows = await auditRowsFor(rx.prescription.id);
      expect(rows, hasLength(1));
      expect(rows.single.action, 'prescription.cancelled');
      expect(rows.single.entityType, 'prescription');
      expect(rows.single.actorId, adminId);
      final values = auditValues(rows.single);
      expect(values['previousStatus'], 'pending');
      expect(values['newStatus'], 'cancelled');
      expect(values['reason'], 'Patient moved to another pharmacy');
    });

    test('Pharmacist cancels a pending prescription', () async {
      final rx = await createRx(10.0);

      await prescriptionService.cancelPrescription(
        prescriptionId: rx.prescription.id,
        cancelledById: pharmacistId,
        reason: 'Prescriber withdrew the prescription',
      );

      final after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.cancelled);
      final rows = await auditRowsFor(rx.prescription.id);
      expect(rows, hasLength(1));
      expect(rows.single.actorId, pharmacistId);
    });

    test(
      'Partially dispensed: cancel preserves dispensed qty, stock, and sale (Admin)',
      () async {
        final rx = await createRx(10.0);
        await dispense(rx, 4.0);
        expect(await stock(), 46.0);
        expect(await salesCount(), 1);

        await prescriptionService.cancelPrescription(
          prescriptionId: rx.prescription.id,
          cancelledById: adminId,
          reason: 'Therapy changed by prescriber',
        );

        final after = await prescriptionDao.getById(rx.prescription.id);
        expect(after!.prescription.status, PrescriptionStatus.cancelled);
        // Dispensed quantity is preserved exactly — NOT reset, NOT topped up.
        expect(
          ScaledValueConverter.storageToQuantity(
            after.items.first.item.quantityDispensed,
          ),
          4.0,
        );
        // Stock is NOT restored and the completed sale is untouched.
        expect(await stock(), 46.0);
        expect(await salesCount(), 1);

        final rows = await auditRowsFor(rx.prescription.id);
        // Phase F: the partial dispense also left its
        // `prescription.dispensed` traceability row for this entity;
        // the cancellation assertions below concern the cancel row.
        final cancelRows = rows
            .where((r) => r.action == 'prescription.cancelled')
            .toList();
        expect(cancelRows, hasLength(1));
        final values = auditValues(cancelRows.single);
        expect(values['previousStatus'], 'partiallyDispensed');
        expect(values['newStatus'], 'cancelled');
      },
    );

    test(
      'Partially dispensed: Pharmacist can also cancel',
      () async {
        final rx = await createRx(10.0);
        await dispense(rx, 3.0);

        await prescriptionService.cancelPrescription(
          prescriptionId: rx.prescription.id,
          cancelledById: pharmacistId,
          reason: 'Patient declined remaining therapy',
        );

        final after = await prescriptionDao.getById(rx.prescription.id);
        expect(after!.prescription.status, PrescriptionStatus.cancelled);
        expect(
          ScaledValueConverter.storageToQuantity(
            after.items.first.item.quantityDispensed,
          ),
          3.0,
        );
        expect(await stock(), 47.0);
      },
    );

    test(
      'Empty and whitespace-only reasons are rejected with no state change and no audit',
      () async {
        final rx = await createRx(10.0);

        await expectLater(
          prescriptionService.cancelPrescription(
            prescriptionId: rx.prescription.id,
            cancelledById: adminId,
            reason: '',
          ),
          throwsA(isA<BusinessLogicException>()),
        );
        await expectLater(
          prescriptionService.cancelPrescription(
            prescriptionId: rx.prescription.id,
            cancelledById: adminId,
            reason: '   ',
          ),
          throwsA(isA<BusinessLogicException>()),
        );

        final after = await prescriptionDao.getById(rx.prescription.id);
        expect(after!.prescription.status, PrescriptionStatus.pending);
        expect(await auditRowsFor(rx.prescription.id), isEmpty);
      },
    );

    test('A fully dispensed prescription cannot be cancelled', () async {
      final rx = await createRx(10.0);
      await dispense(rx, 10.0);

      await expectLater(
        prescriptionService.cancelPrescription(
          prescriptionId: rx.prescription.id,
          cancelledById: adminId,
          reason: 'Too late',
        ),
        throwsA(isA<BusinessLogicException>()),
      );

      final after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.dispensed);
      // The rejected cancel wrote no audit row of its own; the only
      // row for this entity is the dispense's Phase F traceability
      // event.
      final rows = await auditRowsFor(rx.prescription.id);
      expect(
        rows.where((r) => r.action == 'prescription.cancelled'),
        isEmpty,
      );
      expect(rows, hasLength(1));
      expect(rows.single.action, 'prescription.dispensed');
    });

    test(
      'An already cancelled prescription cannot be cancelled again (single audit row)',
      () async {
        final rx = await createRx(10.0);
        await prescriptionService.cancelPrescription(
          prescriptionId: rx.prescription.id,
          cancelledById: pharmacistId,
          reason: 'Duplicate prescription entry',
        );

        await expectLater(
          prescriptionService.cancelPrescription(
            prescriptionId: rx.prescription.id,
            cancelledById: adminId,
            reason: 'Second attempt',
          ),
          throwsA(isA<BusinessLogicException>()),
        );

        final after = await prescriptionDao.getById(rx.prescription.id);
        expect(after!.prescription.status, PrescriptionStatus.cancelled);
        expect(await auditRowsFor(rx.prescription.id), hasLength(1));
      },
    );

    test('Dispensing after cancellation is rejected', () async {
      final rx = await createRx(10.0);
      await prescriptionService.cancelPrescription(
        prescriptionId: rx.prescription.id,
        cancelledById: adminId,
        reason: 'Prescription superseded',
      );

      await expectLater(dispense(rx, 5.0), throwsA(isA<BusinessLogicException>()));

      expect(await salesCount(), 0);
      expect(await stock(), 50.0);
      final after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.cancelled);
      expect(
        ScaledValueConverter.storageToQuantity(
          after.items.first.item.quantityDispensed,
        ),
        0.0,
      );
    });

    test(
      'Concurrent dispense vs cancel: exactly one succeeds, state stays consistent',
      () async {
        final rx = await createRx(10.0);

        Future<bool> attemptDispense() async {
          try {
            await dispense(rx, 10.0);
            return true;
          } catch (_) {
            return false;
          }
        }

        Future<bool> attemptCancel() async {
          try {
            await prescriptionService.cancelPrescription(
              prescriptionId: rx.prescription.id,
              cancelledById: adminId,
              reason: 'Racing cancellation',
            );
            return true;
          } catch (_) {
            return false;
          }
        }

        final results = await Future.wait([
          attemptDispense(),
          attemptCancel(),
        ]);
        final dispenseWon = results[0];
        final cancelWon = results[1];
        expect(
          dispenseWon != cancelWon,
          isTrue,
          reason: 'exactly one of dispense/cancel may succeed',
        );

        final after = await prescriptionDao.getById(rx.prescription.id);
        final audit = await auditRowsFor(rx.prescription.id);
        if (cancelWon) {
          expect(after!.prescription.status, PrescriptionStatus.cancelled);
          expect(await stock(), 50.0);
          expect(await salesCount(), 0);
          // The losing dispense rolled back WITH its Phase F
          // traceability event: only the cancel row remains.
          expect(audit, hasLength(1));
          expect(audit.single.action, 'prescription.cancelled');
        } else {
          expect(after!.prescription.status, PrescriptionStatus.dispensed);
          expect(await stock(), 40.0);
          expect(await salesCount(), 1);
          // The winning dispense committed exactly its Phase F
          // traceability event; the losing cancel wrote nothing.
          expect(audit, hasLength(1));
          expect(audit.single.action, 'prescription.dispensed');
        }
      },
    );

    test(
      'Concurrent double cancel: exactly one succeeds, exactly one audit row',
      () async {
        final rx = await createRx(10.0);

        Future<bool> attempt(String actorId) async {
          try {
            await prescriptionService.cancelPrescription(
              prescriptionId: rx.prescription.id,
              cancelledById: actorId,
              reason: 'Racing cancel',
            );
            return true;
          } catch (_) {
            return false;
          }
        }

        final results = await Future.wait([
          attempt(adminId),
          attempt(pharmacistId),
        ]);
        expect(results.where((ok) => ok), hasLength(1));

        final after = await prescriptionDao.getById(rx.prescription.id);
        expect(after!.prescription.status, PrescriptionStatus.cancelled);
        expect(await auditRowsFor(rx.prescription.id), hasLength(1));
      },
    );
  });

  // ---------- purchase-order cancellation ----------

  group('Purchase-order cancellation', () {
    test('Admin cancels a draft purchase order', () async {
      final po = await createPo(20.0);
      await purchaseDao.updateStatus(po.purchase.id, PurchaseStatus.draft);

      await purchaseService.cancelPurchaseOrder(
        purchaseId: po.purchase.id,
        cancelledById: adminId,
        reason: 'Draft created by mistake',
      );

      final after = await purchaseDao.getById(po.purchase.id);
      expect(after!.purchase.status, PurchaseStatus.cancelled);
      final rows = await auditRowsFor(po.purchase.id);
      expect(rows, hasLength(1));
      expect(rows.single.action, 'purchase_order.cancelled');
      expect(rows.single.entityType, 'purchase_order');
      expect(rows.single.actorId, adminId);
      final values = auditValues(rows.single);
      expect(values['previousStatus'], 'draft');
      expect(values['newStatus'], 'cancelled');
      expect(values['reason'], 'Draft created by mistake');
    });

    test('Admin cancels an ordered purchase order', () async {
      final po = await createPo(20.0);
      expect(po.purchase.status, PurchaseStatus.ordered);

      await purchaseService.cancelPurchaseOrder(
        purchaseId: po.purchase.id,
        cancelledById: adminId,
        reason: 'Supplier cannot fulfil',
      );

      final after = await purchaseDao.getById(po.purchase.id);
      expect(after!.purchase.status, PurchaseStatus.cancelled);
      final rows = await auditRowsFor(po.purchase.id);
      expect(rows, hasLength(1));
      final values = auditValues(rows.single);
      expect(values['previousStatus'], 'ordered');
      expect(values['newStatus'], 'cancelled');
      expect(await stock(), 50.0);
    });

    test('Terminal status label is exactly as approved', () {
      expect(
        PurchaseStatus.partiallyReceivedAndCancelled.label,
        'Partially received and cancelled',
      );
      expect(PurchaseStatus.partiallyReceivedAndCancelled.name,
          'partiallyReceivedAndCancelled');
      // Existing stored values keep their indices/meanings.
      expect(PurchaseStatus.draft.index, 0);
      expect(PurchaseStatus.ordered.index, 1);
      expect(PurchaseStatus.partiallyReceived.index, 2);
      expect(PurchaseStatus.received.index, 3);
      expect(PurchaseStatus.cancelled.index, 4);
      expect(PurchaseStatus.partiallyReceivedAndCancelled.index, 5);
    });

    test(
      'Partially received PO cancels to partiallyReceivedAndCancelled; receipts and stock preserved',
      () async {
        final po = await createPo(20.0);
        await receive(po, 10.0);
        expect(await stock(), 60.0);
        expect(await receivedTotal(po.purchase.id), 10.0);
        final receiptRowsBefore =
            (await purchaseDao.getReceiptItemsForPurchase(po.purchase.id))
                .length;
        final afterReceive = await purchaseDao.getById(po.purchase.id);
        expect(
          afterReceive!.purchase.status,
          PurchaseStatus.partiallyReceived,
        );

        await purchaseService.cancelPurchaseOrder(
          purchaseId: po.purchase.id,
          cancelledById: adminId,
          reason: 'Balance no longer needed',
        );

        final after = await purchaseDao.getById(po.purchase.id);
        expect(
          after!.purchase.status,
          PurchaseStatus.partiallyReceivedAndCancelled,
        );
        // Received quantities, receipt history, and stock are untouched.
        expect(await receivedTotal(po.purchase.id), 10.0);
        expect(
          (await purchaseDao.getReceiptItemsForPurchase(po.purchase.id))
              .length,
          receiptRowsBefore,
        );
        expect(await stock(), 60.0);

        final rows = await auditRowsFor(po.purchase.id);
        expect(rows, hasLength(1));
        final values = auditValues(rows.single);
        expect(values['previousStatus'], 'partiallyReceived');
        expect(values['newStatus'], 'partiallyReceivedAndCancelled');
        expect(values['reason'], 'Balance no longer needed');
      },
    );

    test(
      'Pharmacist cannot cancel a purchase order (AuthorizationException, no audit)',
      () async {
        final po = await createPo(20.0);

        await expectLater(
          purchaseService.cancelPurchaseOrder(
            purchaseId: po.purchase.id,
            cancelledById: pharmacistId,
            reason: 'Pharmacist attempt',
          ),
          throwsA(isA<AuthorizationException>()),
        );

        final after = await purchaseDao.getById(po.purchase.id);
        expect(after!.purchase.status, PurchaseStatus.ordered);
        expect(await auditRowsFor(po.purchase.id), isEmpty);
      },
    );

    test(
      'Receiving is rejected after plain cancel and after partial cancel',
      () async {
        // Plain cancel from ordered.
        final po1 = await createPo(20.0);
        await purchaseService.cancelPurchaseOrder(
          purchaseId: po1.purchase.id,
          cancelledById: adminId,
          reason: 'No longer needed',
        );
        await expectLater(
          receive(po1, 5.0, batchNumber: 'LATE-1'),
          throwsA(isA<BusinessLogicException>()),
        );

        // Partial receive, then partial-cancel.
        final po2 = await createPo(20.0);
        await receive(po2, 10.0, batchNumber: 'PO-BATCH-2');
        await purchaseService.cancelPurchaseOrder(
          purchaseId: po2.purchase.id,
          cancelledById: adminId,
          reason: 'Close the balance',
        );
        await expectLater(
          receive(po2, 5.0, batchNumber: 'LATE-2'),
          throwsA(isA<BusinessLogicException>()),
        );

        // Only po2's legitimate 10 units ever landed.
        expect(await receivedTotal(po1.purchase.id), 0.0);
        expect(await receivedTotal(po2.purchase.id), 10.0);
        expect(await stock(), 60.0);
      },
    );

    test(
      'Empty reason is rejected for purchase orders, no audit written',
      () async {
        final po = await createPo(20.0);

        await expectLater(
          purchaseService.cancelPurchaseOrder(
            purchaseId: po.purchase.id,
            cancelledById: adminId,
            reason: '   ',
          ),
          throwsA(isA<BusinessLogicException>()),
        );

        final after = await purchaseDao.getById(po.purchase.id);
        expect(after!.purchase.status, PurchaseStatus.ordered);
        expect(await auditRowsFor(po.purchase.id), isEmpty);
      },
    );

    test(
      'Received, cancelled, and partiallyReceivedAndCancelled orders cannot be cancelled',
      () async {
        // Fully received.
        final poReceived = await createPo(20.0);
        await receive(poReceived, 20.0, batchNumber: 'FULL-1');
        final receivedState = await purchaseDao.getById(poReceived.purchase.id);
        expect(receivedState!.purchase.status, PurchaseStatus.received);
        await expectLater(
          purchaseService.cancelPurchaseOrder(
            purchaseId: poReceived.purchase.id,
            cancelledById: adminId,
            reason: 'Too late',
          ),
          throwsA(isA<BusinessLogicException>()),
        );

        // Already cancelled (plain).
        final poCancelled = await createPo(20.0);
        await purchaseService.cancelPurchaseOrder(
          purchaseId: poCancelled.purchase.id,
          cancelledById: adminId,
          reason: 'First cancel',
        );
        await expectLater(
          purchaseService.cancelPurchaseOrder(
            purchaseId: poCancelled.purchase.id,
            cancelledById: adminId,
            reason: 'Second cancel',
          ),
          throwsA(isA<BusinessLogicException>()),
        );
        expect(await auditRowsFor(poCancelled.purchase.id), hasLength(1));

        // Already partiallyReceivedAndCancelled.
        final poPartial = await createPo(20.0);
        await receive(poPartial, 10.0, batchNumber: 'PART-1');
        await purchaseService.cancelPurchaseOrder(
          purchaseId: poPartial.purchase.id,
          cancelledById: adminId,
          reason: 'Close balance',
        );
        await expectLater(
          purchaseService.cancelPurchaseOrder(
            purchaseId: poPartial.purchase.id,
            cancelledById: adminId,
            reason: 'Cancel again',
          ),
          throwsA(isA<BusinessLogicException>()),
        );
        final partialState = await purchaseDao.getById(poPartial.purchase.id);
        expect(
          partialState!.purchase.status,
          PurchaseStatus.partiallyReceivedAndCancelled,
        );
        expect(await auditRowsFor(poPartial.purchase.id), hasLength(1));
        expect(await auditRowsFor(poReceived.purchase.id), isEmpty);
      },
    );

    test(
      'Concurrent receive vs cancel: exactly one succeeds, state stays consistent',
      () async {
        final po = await createPo(20.0);

        Future<bool> attemptReceive() async {
          try {
            await receive(po, 20.0, batchNumber: 'RACE-1');
            return true;
          } catch (_) {
            return false;
          }
        }

        Future<bool> attemptCancel() async {
          try {
            await purchaseService.cancelPurchaseOrder(
              purchaseId: po.purchase.id,
              cancelledById: adminId,
              reason: 'Racing cancellation',
            );
            return true;
          } catch (_) {
            return false;
          }
        }

        final results = await Future.wait([attemptReceive(), attemptCancel()]);
        final receiveWon = results[0];
        final cancelWon = results[1];
        expect(
          receiveWon != cancelWon,
          isTrue,
          reason: 'exactly one of receive/cancel may succeed',
        );

        final after = await purchaseDao.getById(po.purchase.id);
        final audit = await auditRowsFor(po.purchase.id);
        if (receiveWon) {
          expect(after!.purchase.status, PurchaseStatus.received);
          expect(await receivedTotal(po.purchase.id), 20.0);
          expect(await stock(), 70.0);
          expect(audit, isEmpty);
        } else {
          expect(after!.purchase.status, PurchaseStatus.cancelled);
          expect(await receivedTotal(po.purchase.id), 0.0);
          expect(await stock(), 50.0);
          expect(audit, hasLength(1));
        }
      },
    );
  });
}
