import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/storage_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/patient_dao.dart';
import 'package:pharmacy_flutter/data/daos/prescription_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/audit_log_service.dart' as audit;
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/prescription_service.dart';
import '../support/sales_pin_test_helper.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';
import 'package:pharmacy_flutter/ui/audit/audit_log_page.dart';

/// Phase F: prescription-to-sale traceability.
///
/// A successful dispense must write exactly ONE `prescription.dispensed`
/// audit row INSIDE the dispense transaction, linking the prescription
/// (entity) to the created sale (saleId + invoiceNumber + the items
/// dispensed in that operation). Failure anywhere — including failure
/// of the audit insert itself — must roll back the sale, the stock
/// deduction, the prescription updates, AND the event together.
class _FailingPrescriptionDao implements IPrescriptionDao {
  final IPrescriptionDao _delegate;

  const _FailingPrescriptionDao(this._delegate);

  @override
  Future<List<PrescriptionWithDetails>> getAll(
    String pharmacyId, {
    PrescriptionStatus? status,
  }) {
    return _delegate.getAll(pharmacyId, status: status);
  }

  @override
  Stream<List<PrescriptionWithDetails>> watchAll(
    String pharmacyId, {
    PrescriptionStatus? status,
  }) {
    return _delegate.watchAll(pharmacyId, status: status);
  }

  @override
  Future<PrescriptionWithDetails?> getById(String id) {
    return _delegate.getById(id);
  }

  @override
  Future<List<PrescriptionWithDetails>> getByPatientId(
    String pharmacyId,
    String patientId,
  ) {
    return _delegate.getByPatientId(pharmacyId, patientId);
  }

  @override
  Future<Prescription> insertPrescription(PrescriptionsCompanion entry) {
    return _delegate.insertPrescription(entry);
  }

  @override
  Future<void> insertPrescriptionItems(
    List<PrescriptionItemsCompanion> items,
  ) {
    return _delegate.insertPrescriptionItems(items);
  }

  @override
  Future<bool> updateStatus(String id, PrescriptionStatus status) {
    return _delegate.updateStatus(id, status);
  }

  // Throws AFTER the sale has been fully written — the same injection
  // point as the Milestone 1 Item 3 rollback test.
  @override
  Future<bool> updateItemDispensedQuantity(
    String itemId,
    double newQuantity,
  ) {
    throw StateError('injected failure after sale insert');
  }
}

/// An [AuthNotifier] pinned to a fixed signed-in state (E5 harness
/// pattern) for the Audit Log Viewer widget tests.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  late AppDatabase db;
  late PrescriptionDao prescriptionDao;
  late PatientDao patientDao;
  late SaleDao saleDao;
  late BatchDao batchDao;
  late InventoryDao inventoryDao;
  late AuthDao authDao;
  late AuditDao auditDao;
  late SaleService saleService;
  late PrescriptionService prescriptionService;
  late audit.AuditLogService auditLogService;

  final pharmacyId = UuidGenerator.v4();
  final otherPharmacyId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final otherAdminId = UuidGenerator.v4();
  final patientId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();
  final secondMedicineId = UuidGenerator.v4();
  final lowStockMedicineId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    prescriptionDao = PrescriptionDao(db);
    patientDao = PatientDao(db);
    saleDao = SaleDao(db);
    batchDao = BatchDao(db);
    inventoryDao = InventoryDao(db);
    authDao = AuthDao(db);
    auditDao = AuditDao(db);

    saleService = SaleService(db, saleDao, batchDao, inventoryDao);
    prescriptionService =
        PrescriptionService(db, prescriptionDao, saleService);
    auditLogService = audit.AuditLogService(
      auditDao,
      authDao,
      AuthorizationService(authDao),
    );

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Apotek Sehat'),
        timezone: const drift.Value('Africa/Khartoum'),
      ),
    );
    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(otherPharmacyId),
        name: const drift.Value('Apotek Lain'),
        timezone: const drift.Value('Africa/Khartoum'),
      ),
    );

    final pharmacistRole = await authDao.insertRole(
      RolesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        name: const drift.Value(RoleName.pharmacist),
      ),
    );
    final adminRole = await authDao.insertRole(
      RolesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        name: const drift.Value(RoleName.admin),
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

    // Feature D: the dispensing user authorizes with a PIN. The hash
    // is written directly because this fixture asserts on the audit
    // table's total row count — its baseline must stay empty.
    await SalesPinTestHelper.setPinDirect(db, pharmacistId);
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(adminId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(adminRole.id),
        name: const drift.Value('Admin Sehat'),
        username: const drift.Value('admin'),
        passwordHash: const drift.Value('hash'),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(otherAdminId),
        pharmacyId: drift.Value(otherPharmacyId),
        roleId: drift.Value(adminRole.id),
        name: const drift.Value('Admin Lain'),
        username: const drift.Value('admin-lain'),
        passwordHash: const drift.Value('hash'),
      ),
    );

    await patientDao.insert(
      PatientsCompanion(
        id: drift.Value(patientId),
        pharmacyId: drift.Value(pharmacyId),
        patientNumber: const drift.Value('RM-001'),
        firstName: const drift.Value('Ahmad'),
        lastName: const drift.Value('Subarjo'),
      ),
    );

    await db.into(db.categories).insert(
          CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('Antihipertensi'),
          ),
        );

    Future<void> seedMedicine(
      String id,
      String name,
      double price,
      double stock,
      String batchNumber,
    ) async {
      await db.into(db.medicines).insert(
            MedicinesCompanion(
              id: drift.Value(id),
              pharmacyId: drift.Value(pharmacyId),
              categoryId: drift.Value(categoryId),
              name: drift.Value(name),
              dosageForm: const drift.Value('Tablet'),
              baseUnit: const drift.Value('Strip'),
              sellingPrice:
                  drift.Value(ScaledValueConverter.moneyToStorage(price)),
            ),
          );
      await batchDao.insert(
        BatchesCompanion(
          id: drift.Value(UuidGenerator.v4()),
          pharmacyId: drift.Value(pharmacyId),
          medicineId: drift.Value(id),
          batchNumber: drift.Value(batchNumber),
          expiryDate: drift.Value(dateToExpiryString(
              DateTime.now().add(const Duration(days: 180)))),
          purchasePrice:
              drift.Value(ScaledValueConverter.moneyToStorage(1000.0)),
          receivedQuantity:
              drift.Value(ScaledValueConverter.quantityToStorage(stock)),
          currentQuantity:
              drift.Value(ScaledValueConverter.quantityToStorage(stock)),
        ),
      );
    }

    await seedMedicine(medicineId, 'Amlodipine 10mg', 25000.0, 50.0, 'AML-001');
    await seedMedicine(
        secondMedicineId, 'Losartan 50mg', 10000.0, 20.0, 'LOS-001');
    await seedMedicine(
        lowStockMedicineId, 'Captopril 25mg', 25000.0, 5.0, 'CAP-001');
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  // -------------------------------------------------------------------
  // Helpers
  // -------------------------------------------------------------------

  Future<PrescriptionWithDetails> createRx(
    List<({String medicineId, double qty})> items,
  ) {
    return prescriptionService.createPrescription(
      pharmacyId: pharmacyId,
      patientId: patientId,
      createdById: pharmacistId,
      prescriberName: 'dr. Budi Santoso, Sp.JP',
      prescriptionDate: DateTime.now(),
      items: [
        for (final item in items)
          CreatePrescriptionItemInput(
            medicineId: item.medicineId,
            quantityPrescribed: item.qty,
          ),
      ],
    );
  }

  Future<SaleWithDetails> dispenseItems(
    PrescriptionService service,
    PrescriptionWithDetails rx,
    List<({String medicineId, double qty})> toDispense,
    double paymentAmount,
  ) {
    return service.dispensePrescription(
      prescriptionId: rx.prescription.id,
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      itemsToDispense: [
        for (final d in toDispense)
          DispenseItemInput(
            prescriptionItemId: rx.items
                .firstWhere((it) => it.medicine.id == d.medicineId)
                .item
                .id,
            quantityToDispense: d.qty,
          ),
      ],
      payment: SalePaymentInput(
        method: PaymentMethod.cash,
        amount: paymentAmount,
      ),
    );
  }

  Future<List<AuditLog>> auditRows(String action) async {
    final rows = await (db.select(db.auditLogs)
          ..where((t) => t.action.equals(action)))
        .get();
    return rows;
  }

  Future<List<AuditLog>> dispensedRows() =>
      auditRows('prescription.dispensed');

  Map<String, Object?> payloadOf(AuditLog row) {
    return (jsonDecode(row.newValues!) as Map).cast<String, Object?>();
  }

  /// Aggregated {medicineId: quantity} from a payload's items list.
  Map<String, double> payloadItems(AuditLog row) {
    final items = payloadOf(row)['items'] as List;
    final result = <String, double>{};
    for (final item in items) {
      final map = (item as Map).cast<String, Object?>();
      final id = map['medicineId'] as String;
      final qty = (map['quantity'] as num).toDouble();
      result[id] = (result[id] ?? 0) + qty;
    }
    return result;
  }

  /// Aggregated {medicineId: quantity} from the sale's own stored
  /// items — the ground truth the payload is compared against.
  Map<String, double> saleItems(SaleWithDetails sale) {
    final result = <String, double>{};
    for (final entry in sale.items) {
      final qty = ScaledValueConverter.storageToQuantity(
        entry.item.quantity,
      );
      result[entry.item.medicineId] =
          (result[entry.item.medicineId] ?? 0) + qty;
    }
    return result;
  }

  Future<int> rowCount(Future<List<dynamic>> rows) async => (await rows).length;

  // -------------------------------------------------------------------
  // Successful dispensing
  // -------------------------------------------------------------------

  group('traceability event on successful dispensing', () {
    test('full dispense writes exactly one event linked to the sale',
        () async {
      final rx = await createRx([(medicineId: medicineId, qty: 10.0)]);
      final sale = await dispenseItems(
        prescriptionService,
        rx,
        [(medicineId: medicineId, qty: 10.0)],
        250000.0,
      );

      final rows = await dispensedRows();
      expect(rows, hasLength(1));
      final row = rows.single;
      expect(row.entityType, 'prescription');
      expect(row.entityId, rx.prescription.id);
      expect(row.pharmacyId, pharmacyId);
      expect(row.actorId, pharmacistId);

      final payload = payloadOf(row);
      expect(payload['saleId'], sale.sale.id);
      expect(payload['invoiceNumber'], sale.sale.invoiceNumber);
      // Exactly the approved structure — no extra keys, no patient data.
      expect(payload.keys.toSet(), {'saleId', 'invoiceNumber', 'items'});

      final items = payload['items'] as List;
      expect(items, hasLength(1));
      final item = (items.single as Map).cast<String, Object?>();
      expect(item.keys.toSet(), {'medicineId', 'medicineName', 'quantity'});
      expect(item['medicineId'], medicineId);
      expect(item['medicineName'], 'Amlodipine 10mg');
      expect((item['quantity'] as num).toDouble(), 10.0);

      // Payload items match the sale's own stored items (ground truth).
      expect(payloadItems(row), saleItems(sale));
    });

    test(
      'partial dispenses write one event per operation, each linked '
      'to its own sale',
      () async {
        final rx = await createRx([(medicineId: medicineId, qty: 10.0)]);

        final firstSale = await dispenseItems(
          prescriptionService,
          rx,
          [(medicineId: medicineId, qty: 4.0)],
          100000.0,
        );
        var rows = await dispensedRows();
        expect(rows, hasLength(1));
        expect(payloadOf(rows.single)['saleId'], firstSale.sale.id);
        expect(
          payloadOf(rows.single)['invoiceNumber'],
          firstSale.sale.invoiceNumber,
        );
        expect(payloadItems(rows.single), {medicineId: 4.0});
        expect(payloadItems(rows.single), saleItems(firstSale));

        final secondSale = await dispenseItems(
          prescriptionService,
          rx,
          [(medicineId: medicineId, qty: 6.0)],
          150000.0,
        );
        rows = await dispensedRows();
        expect(rows, hasLength(2));
        final bySaleId = {
          for (final row in rows) payloadOf(row)['saleId'] as String: row,
        };
        expect(bySaleId.keys.toSet(), {firstSale.sale.id, secondSale.sale.id});
        expect(payloadItems(bySaleId[secondSale.sale.id]!), {
          medicineId: 6.0,
        });
        expect(payloadItems(bySaleId[secondSale.sale.id]!),
            saleItems(secondSale));
        expect(
          payloadOf(bySaleId[secondSale.sale.id]!)['invoiceNumber'],
          secondSale.sale.invoiceNumber,
        );
      },
    );

    test('multi-item dispense records every medicine and quantity',
        () async {
      final rx = await createRx([
        (medicineId: medicineId, qty: 10.0),
        (medicineId: secondMedicineId, qty: 5.0),
      ]);
      final sale = await dispenseItems(
        prescriptionService,
        rx,
        [
          (medicineId: medicineId, qty: 6.0),
          (medicineId: secondMedicineId, qty: 3.0),
        ],
        6 * 25000.0 + 3 * 10000.0,
      );

      final rows = await dispensedRows();
      expect(rows, hasLength(1));
      expect(payloadItems(rows.single), {
        medicineId: 6.0,
        secondMedicineId: 3.0,
      });
      expect(payloadItems(rows.single), saleItems(sale));
      final names = {
        for (final item in payloadOf(rows.single)['items'] as List)
          ((item as Map).cast<String, Object?>())['medicineName'],
      };
      expect(names, {'Amlodipine 10mg', 'Losartan 50mg'});
    });
  });

  // -------------------------------------------------------------------
  // Atomic rollback
  // -------------------------------------------------------------------

  group('atomic rollback', () {
    test(
      'failure after sale creation rolls back sale, stock, '
      'prescription, and the traceability event',
      () async {
        final rx = await createRx([(medicineId: medicineId, qty: 10.0)]);
        final failingService = PrescriptionService(
          db,
          _FailingPrescriptionDao(prescriptionDao),
          saleService,
        );

        await expectLater(
          dispenseItems(
            failingService,
            rx,
            [(medicineId: medicineId, qty: 10.0)],
            250000.0,
          ),
          throwsStateError,
        );

        expect(await rowCount(db.select(db.sales).get()), 0);
        expect(await rowCount(db.select(db.saleItems).get()), 0);
        expect(await rowCount(db.select(db.payments).get()), 0);
        expect(await rowCount(db.select(db.inventoryTransactions).get()), 0);
        expect(
          await batchDao.getTotalAvailableStock(pharmacyId, medicineId),
          50.0,
        );
        final after = await prescriptionDao.getById(rx.prescription.id);
        expect(after!.prescription.status, PrescriptionStatus.pending);
        expect(
          ScaledValueConverter.storageToQuantity(
            after.items.first.item.quantityDispensed,
          ),
          0.0,
        );
        // No orphan traceability event — and no audit rows at all.
        expect(await dispensedRows(), isEmpty);
        expect(await rowCount(db.select(db.auditLogs).get()), 0);
      },
    );

    test(
      'failure DURING the audit insert rolls back the entire dispense',
      () async {
        final rx = await createRx([(medicineId: medicineId, qty: 10.0)]);

        // A BEFORE INSERT trigger that aborts exactly the
        // traceability insert: the audit write itself is the failure.
        await db.customStatement('''
          CREATE TRIGGER fail_dispensed_audit_insert
          BEFORE INSERT ON audit_logs
          WHEN NEW.action = 'prescription.dispensed'
          BEGIN
            SELECT RAISE(ABORT, 'injected audit insert failure');
          END;
        ''');

        await expectLater(
          dispenseItems(
            prescriptionService,
            rx,
            [(medicineId: medicineId, qty: 10.0)],
            250000.0,
          ),
          throwsA(isA<Exception>()),
        );

        // The ENTIRE dispense rolled back: no sale, no deduction, no
        // prescription change, no event.
        expect(await rowCount(db.select(db.sales).get()), 0);
        expect(await rowCount(db.select(db.saleItems).get()), 0);
        expect(await rowCount(db.select(db.saleItemBatches).get()), 0);
        expect(await rowCount(db.select(db.payments).get()), 0);
        expect(await rowCount(db.select(db.inventoryTransactions).get()), 0);
        expect(
          await batchDao.getTotalAvailableStock(pharmacyId, medicineId),
          50.0,
        );
        final after = await prescriptionDao.getById(rx.prescription.id);
        expect(after!.prescription.status, PrescriptionStatus.pending);
        expect(
          ScaledValueConverter.storageToQuantity(
            after.items.first.item.quantityDispensed,
          ),
          0.0,
        );
        expect(await rowCount(db.select(db.auditLogs).get()), 0);

        // Removing the injected failure lets the SAME prescription
        // dispense cleanly with its event — proving the trigger was
        // the sole cause of the rollback.
        await db.customStatement('DROP TRIGGER fail_dispensed_audit_insert');
        final sale = await dispenseItems(
          prescriptionService,
          rx,
          [(medicineId: medicineId, qty: 10.0)],
          250000.0,
        );
        expect(await rowCount(db.select(db.sales).get()), 1);
        final rows = await dispensedRows();
        expect(rows, hasLength(1));
        expect(payloadOf(rows.single)['saleId'], sale.sale.id);
      },
    );
  });

  // -------------------------------------------------------------------
  // Rejected dispenses write no event
  // -------------------------------------------------------------------

  group('rejected dispenses write no event', () {
    test('insufficient stock', () async {
      final rx = await createRx([(medicineId: lowStockMedicineId, qty: 10.0)]);
      await expectLater(
        dispenseItems(
          prescriptionService,
          rx,
          [(medicineId: lowStockMedicineId, qty: 10.0)],
          250000.0,
        ),
        throwsA(isA<InsufficientStockException>()),
      );
      expect(await dispensedRows(), isEmpty);
      expect(await rowCount(db.select(db.sales).get()), 0);
    });

    test('over-quantity', () async {
      final rx = await createRx([(medicineId: medicineId, qty: 10.0)]);
      await expectLater(
        dispenseItems(
          prescriptionService,
          rx,
          [(medicineId: medicineId, qty: 11.0)],
          275000.0,
        ),
        throwsA(isA<ValidationException>()),
      );
      expect(await dispensedRows(), isEmpty);
      expect(await rowCount(db.select(db.sales).get()), 0);
    });

    test('cancelled prescription', () async {
      final rx = await createRx([(medicineId: medicineId, qty: 10.0)]);
      await prescriptionService.cancelPrescription(
        prescriptionId: rx.prescription.id,
        cancelledById: pharmacistId,
        reason: 'Patient moved away',
      );
      await expectLater(
        dispenseItems(
          prescriptionService,
          rx,
          [(medicineId: medicineId, qty: 1.0)],
          25000.0,
        ),
        throwsA(isA<BusinessLogicException>()),
      );
      expect(await dispensedRows(), isEmpty);
      // The cancellation's own event is unaffected.
      expect(await auditRows('prescription.cancelled'), hasLength(1));
    });

    test('repeat dispense after full dispense adds no second event',
        () async {
      final rx = await createRx([(medicineId: medicineId, qty: 10.0)]);
      await dispenseItems(
        prescriptionService,
        rx,
        [(medicineId: medicineId, qty: 10.0)],
        250000.0,
      );
      expect(await dispensedRows(), hasLength(1));

      await expectLater(
        dispenseItems(
          prescriptionService,
          rx,
          [(medicineId: medicineId, qty: 1.0)],
          25000.0,
        ),
        throwsA(isA<BusinessLogicException>()),
      );
      expect(await dispensedRows(), hasLength(1));
      expect(await rowCount(db.select(db.sales).get()), 1);
    });
  });

  // -------------------------------------------------------------------
  // Authorization and pharmacy isolation
  // -------------------------------------------------------------------

  group('authorization and pharmacy isolation', () {
    test('unknown actor cannot dispense and writes no event', () async {
      final rx = await createRx([(medicineId: medicineId, qty: 10.0)]);
      await expectLater(
        prescriptionService.dispensePrescription(
          prescriptionId: rx.prescription.id,
          pharmacyId: pharmacyId,
          salesPin: SalesPinTestHelper.unmatchedPin,
          itemsToDispense: [
            DispenseItemInput(
              prescriptionItemId: rx.items.first.item.id,
              quantityToDispense: 10.0,
            ),
          ],
          payment: const SalePaymentInput(
            method: PaymentMethod.cash,
            amount: 250000.0,
          ),
        ),
        throwsA(isA<AuthorizationException>()),
      );
      expect(await dispensedRows(), isEmpty);
      expect(await rowCount(db.select(db.sales).get()), 0);
    });

    test(
      'the event is visible to an admin of the same pharmacy only, '
      'through AuditLogService',
      () async {
        final rx = await createRx([(medicineId: medicineId, qty: 10.0)]);
        final sale = await dispenseItems(
          prescriptionService,
          rx,
          [(medicineId: medicineId, qty: 10.0)],
          250000.0,
        );

        // Same-pharmacy admin sees exactly the event, filtered by
        // action, with the traceability summary attached.
        final page = await auditLogService.getEntries(
          adminId,
          action: 'prescription.dispensed',
        );
        expect(page.totalCount, 1);
        final entry = page.entries.single;
        expect(entry.action, 'prescription.dispensed');
        expect(entry.actionLabelKey, 'auditAction.prescription.dispensed');
        expect(entry.actorName, 'Apoteker Jaga');
        final invoiceField = entry.summary.firstWhere(
          (f) => f.labelKey == 'invoiceNo',
        );
        expect(invoiceField.value, sale.sale.invoiceNumber);

        // An admin of ANOTHER pharmacy never sees it.
        final otherPage = await auditLogService.getEntries(otherAdminId);
        expect(otherPage.totalCount, 0);
        expect(otherPage.entries, isEmpty);

        // A pharmacist cannot read the audit trail at all.
        await expectLater(
          auditLogService.getEntries(pharmacistId),
          throwsA(isA<AuthorizationException>()),
        );
      },
    );
  });

  // -------------------------------------------------------------------
  // Formatter
  // -------------------------------------------------------------------

  group('AuditPayloadFormatter — prescription.dispensed', () {
    var rowSeq = 0;

    String dtoText(audit.AuditLogEntryView view) {
      final buffer = StringBuffer()
        ..write(view.action)
        ..write('|')
        ..write(view.actionLabelKey)
        ..write('|')
        ..write(view.entityType)
        ..write('|')
        ..write(view.actorName ?? '')
        ..write('|')
        ..write(view.id);
      for (final field in view.summary) {
        buffer
          ..write('|')
          ..write(field.labelKey)
          ..write('=')
          ..write(field.value);
      }
      return buffer.toString();
    }

    Future<audit.AuditLogEntryView> formatRow({
      required Object? newValues,
      String action = 'prescription.dispensed',
    }) async {
      rowSeq++;
      final id = 'fmt-row-$rowSeq';
      await auditDao.insert(
        AuditLogsCompanion(
          id: drift.Value(id),
          pharmacyId: drift.Value(pharmacyId),
          actorId: drift.Value(pharmacistId),
          action: drift.Value(action),
          entityType: const drift.Value('prescription'),
          entityId: const drift.Value('rx-fmt'),
          newValues: drift.Value(
            newValues is String ? newValues : jsonEncode(newValues),
          ),
          createdAt: drift.Value(5000 + rowSeq),
        ),
      );
      final rows = await auditDao.getAll(pharmacyId, limit: 1000);
      return audit.AuditPayloadFormatter.toView(
        rows.firstWhere((r) => r.log.id == id),
      );
    }

    test('well-formed payload renders invoice, sale id, and items',
        () async {
      final view = await formatRow(
        newValues: {
          'saleId': 'sale-123',
          'invoiceNumber': 'INV-2026-001',
          'items': [
            {
              'medicineId': 'med-1',
              'medicineName': 'Amlodipine 10mg',
              'quantity': 4.0,
            },
            {
              'medicineId': 'med-2',
              'medicineName': 'Losartan 50mg',
              'quantity': 2.5,
            },
          ],
        },
      );
      expect(view.actionLabelKey, 'auditAction.prescription.dispensed');
      final byLabel = {
        for (final f in view.summary) f.labelKey: f.value,
      };
      expect(byLabel['invoiceNo'], 'INV-2026-001');
      expect(byLabel['auditFieldSaleId'], 'sale-123');
      final itemValues = [
        for (final f in view.summary)
          if (f.labelKey == 'items') f.value,
      ];
      expect(itemValues, ['Amlodipine 10mg × 4', 'Losartan 50mg × 2.5']);
    });

    test('extra unexpected keys — including patient-shaped ones — '
        'never surface', () async {
      final view = await formatRow(
        newValues: {
          'saleId': 'sale-9',
          'invoiceNumber': 'INV-9',
          'patientId': 'SentinelPatientId',
          'patientName': 'Sentinel Patient Name',
          'items': [
            {
              'medicineId': 'med-1',
              'medicineName': 'Amlodipine 10mg',
              'quantity': 1.0,
              'patientName': 'Nested Sentinel',
            },
          ],
        },
      );
      final text = dtoText(view);
      expect(text, isNot(contains('Sentinel')));
      expect(text, contains('INV-9'));
      expect(text, contains('Amlodipine 10mg × 1'));
      expect(view.summary, hasLength(3));
    });

    test('malformed JSON fails safely with an empty summary', () async {
      final view = await formatRow(newValues: '{not json');
      expect(view.summary, isEmpty);
      expect(view.action, 'prescription.dispensed');
    });

    test('null payload fails safely', () async {
      final view = await formatRow(newValues: null);
      expect(view.summary, isEmpty);
    });

    test('missing saleId still renders invoice and items', () async {
      final view = await formatRow(
        newValues: {
          'invoiceNumber': 'INV-77',
          'items': [
            {'medicineId': 'm', 'medicineName': 'Med', 'quantity': 3},
          ],
        },
      );
      final labels = [for (final f in view.summary) f.labelKey];
      expect(labels, isNot(contains('auditFieldSaleId')));
      expect(labels, containsAll(['invoiceNo', 'items']));
    });

    test('items that is not a list is ignored safely', () async {
      final view = await formatRow(
        newValues: {
          'saleId': 'sale-1',
          'invoiceNumber': 'INV-1',
          'items': 'not-a-list',
        },
      );
      final labels = [for (final f in view.summary) f.labelKey];
      expect(labels, ['invoiceNo', 'auditFieldSaleId']);
    });

    test('junk item entries are skipped individually', () async {
      final view = await formatRow(
        newValues: {
          'saleId': 'sale-2',
          'invoiceNumber': 'INV-2',
          'items': [
            42,
            {'medicineName': 'NoQuantity'},
            {'medicineName': 'BadQuantity', 'quantity': 'lots'},
            {'medicineId': 'm3', 'medicineName': 'Good Med', 'quantity': 7},
          ],
        },
      );
      final itemValues = [
        for (final f in view.summary)
          if (f.labelKey == 'items') f.value,
      ];
      expect(itemValues, ['Good Med × 7']);
    });

    test('empty items list renders only the sale reference', () async {
      final view = await formatRow(
        newValues: {
          'saleId': 'sale-3',
          'invoiceNumber': 'INV-3',
          'items': <Object?>[],
        },
      );
      final labels = [for (final f in view.summary) f.labelKey];
      expect(labels, ['invoiceNo', 'auditFieldSaleId']);
    });

    test(
      'non-regression: prescription.cancelled still hides its reason',
      () async {
        final view = await formatRow(
          action: 'prescription.cancelled',
          newValues: {
            'previousStatus': 'pending',
            'newStatus': 'cancelled',
            'reason': 'SentinelFreeTextReason',
          },
        );
        final text = dtoText(view);
        expect(text, isNot(contains('SentinelFreeTextReason')));
        expect(view.summary.single.labelKey, 'status');
        expect(view.summary.single.value, 'pending → cancelled');
      },
    );
  });

  // -------------------------------------------------------------------
  // Audit Log Viewer (widget)
  // -------------------------------------------------------------------

  group('Audit Log Viewer — prescription.dispensed', () {
    Future<void> seedDispensedRow() {
      return db.into(db.auditLogs).insert(
            AuditLogsCompanion(
              id: drift.Value(UuidGenerator.v4()),
              pharmacyId: drift.Value(pharmacyId),
              actorId: drift.Value(pharmacistId),
              action: const drift.Value('prescription.dispensed'),
              entityType: const drift.Value('prescription'),
              entityId: const drift.Value('rx-widget'),
              newValues: drift.Value(
                jsonEncode({
                  'saleId': 'sale-widget-1',
                  'invoiceNumber': 'INV-F-0001',
                  'items': [
                    {
                      'medicineId': medicineId,
                      'medicineName': 'Amlodipine 10mg',
                      'quantity': 4.0,
                    },
                  ],
                }),
              ),
              createdAt: const drift.Value(1700000000000),
            ),
          );
    }

    Future<void> pumpViewer(
      WidgetTester tester, {
      Locale locale = const Locale('en'),
    }) async {
      final pharmacy = await (db.select(db.pharmacies)
            ..where((t) => t.id.equals(pharmacyId)))
          .getSingle();
      PharmacyRuntimeConfig.apply(pharmacy);
      final admin = await (db.select(db.users)
            ..where((t) => t.id.equals(adminId)))
          .getSingle();

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            authStateProvider.overrideWith(
              (ref) => FixedAuthNotifier(
                ref,
                AuthState(currentUser: admin, currentPharmacy: pharmacy),
              ),
            ),
          ],
          child: MaterialApp(
            locale: locale,
            supportedLocales: const [Locale('en'), Locale('ar')],
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: const AuditLogPage(),
          ),
        ),
      );
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
    }

    Future<void> disposeViewer(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }

    testWidgets('renders the traceability record in English', (
      tester,
    ) async {
      await seedDispensedRow();
      await pumpViewer(tester);

      expect(find.text('Prescription dispensed'), findsOneWidget);
      expect(find.textContaining('INV-F-0001'), findsOneWidget);
      expect(find.textContaining('sale-widget-1'), findsOneWidget);
      expect(
        find.textContaining('Amlodipine 10mg × 4'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await disposeViewer(tester);
    });

    testWidgets('renders the traceability record in Arabic', (
      tester,
    ) async {
      await seedDispensedRow();
      await pumpViewer(tester, locale: const Locale('ar'));

      expect(find.text('تم صرف وصفة طبية'), findsOneWidget);
      expect(find.textContaining('INV-F-0001'), findsOneWidget);
      expect(
        find.textContaining('Amlodipine 10mg × 4'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await disposeViewer(tester);
    });
  });
}
