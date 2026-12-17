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
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/prescription_service.dart';
import '../support/sales_pin_test_helper.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';

/// A prescription DAO that delegates everything to the real DAO except
/// [updateItemDispensedQuantity], which always throws. In the dispensing
/// flow that call happens AFTER the sale has been fully written (sale,
/// items, batch deductions, inventory ledger, payment) — so if the
/// dispense is truly one atomic transaction, the injected failure must
/// roll back every one of those writes.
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

  // Added for Completion Phase A: IPrescriptionDao gained
  // getByPatientId (patient history); the fake delegates it like
  // every other read.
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

  @override
  Future<bool> updateItemDispensedQuantity(
    String itemId,
    double newQuantity,
  ) {
    throw StateError('injected failure after sale insert');
  }
}

void main() {
  late AppDatabase db;
  late PrescriptionDao prescriptionDao;
  late PatientDao patientDao;
  late SaleDao saleDao;
  late BatchDao batchDao;
  late InventoryDao inventoryDao;
  late AuthDao authDao;
  late SaleService saleService;
  late PrescriptionService prescriptionService;

  final pharmacyId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final patientId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();
  // Second medicine whose stock (5) is deliberately below the prescribed
  // quantity used by the insufficient-stock test (10).
  final lowStockMedicineId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    prescriptionDao = PrescriptionDao(db);
    patientDao = PatientDao(db);
    saleDao = SaleDao(db);
    batchDao = BatchDao(db);
    inventoryDao = InventoryDao(db);
    authDao = AuthDao(db);

    saleService = SaleService(db, saleDao, batchDao, inventoryDao);
    prescriptionService =
        PrescriptionService(db, prescriptionDao, saleService);

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Apotek Sehat'),
      ),
    );

    final role = await authDao.insertRole(
      RolesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        name: const drift.Value(RoleName.pharmacist),
      ),
    );

    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(pharmacistId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(role.id),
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
            sellingPrice:
                drift.Value(ScaledValueConverter.moneyToStorage(25000.0)),
            // Automatic Selling Price: this suite asserts dispense
            // totals at the hand-set price across two dispenses, so
            // the fixture price is a manual override — automatic
            // recalculation after the first dispense must not move
            // it (that behaviour is covered by pricing tests).
            sellingPriceIsOverride: const drift.Value(true),
          ),
        );

    // Initial stock: 50 units
    await batchDao.insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: const drift.Value('AML-001'),
        expiryDate: drift.Value(dateToExpiryString(
            DateTime.now().add(const Duration(days: 180)))),
        purchasePrice:
            drift.Value(ScaledValueConverter.moneyToStorage(18000.0)),
        receivedQuantity:
            drift.Value(ScaledValueConverter.quantityToStorage(50.0)),
        currentQuantity:
            drift.Value(ScaledValueConverter.quantityToStorage(50.0)),
      ),
    );

    await db.into(db.medicines).insert(
          MedicinesCompanion(
            id: drift.Value(lowStockMedicineId),
            pharmacyId: drift.Value(pharmacyId),
            categoryId: drift.Value(categoryId),
            name: const drift.Value('Losartan 50mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice:
                drift.Value(ScaledValueConverter.moneyToStorage(25000.0)),
          ),
        );

    // Low stock: only 5 units
    await batchDao.insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(lowStockMedicineId),
        batchNumber: const drift.Value('LOS-001'),
        expiryDate: drift.Value(dateToExpiryString(
            DateTime.now().add(const Duration(days: 180)))),
        purchasePrice:
            drift.Value(ScaledValueConverter.moneyToStorage(18000.0)),
        receivedQuantity:
            drift.Value(ScaledValueConverter.quantityToStorage(5.0)),
        currentQuantity:
            drift.Value(ScaledValueConverter.quantityToStorage(5.0)),
      ),
    );
  });

  tearDown(() async {
    await db.close();
  });

  Future<PrescriptionWithDetails> createRx(String medId, double qty) {
    return prescriptionService.createPrescription(
      pharmacyId: pharmacyId,
      patientId: patientId,
      createdById: pharmacistId,
      prescriberName: 'dr. Budi Santoso, Sp.JP',
      prescriptionDate: DateTime.now(),
      items: [
        CreatePrescriptionItemInput(
          medicineId: medId,
          quantityPrescribed: qty,
          directions: '1x1 malam hari',
        ),
      ],
    );
  }

  Future<SaleWithDetails> dispense(
    PrescriptionService service,
    PrescriptionWithDetails rx,
    double qty,
    double paymentAmount,
  ) {
    return service.dispensePrescription(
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
        amount: paymentAmount,
      ),
    );
  }

  Future<int> rowCount(Future<List<dynamic>> rows) async => (await rows).length;

  test(
    'Fault injection: failure after sale insert rolls back EVERYTHING',
    () async {
      final rx = await createRx(medicineId, 10.0);

      final failingService = PrescriptionService(
        db,
        _FailingPrescriptionDao(prescriptionDao),
        saleService,
      );

      await expectLater(
        dispense(failingService, rx, 10.0, 250000.0),
        throwsStateError,
      );

      // (a)-(d) No sale-side rows of any kind survived the rollback.
      expect(await rowCount(db.select(db.sales).get()), 0, reason: 'sales');
      expect(await rowCount(db.select(db.saleItems).get()), 0,
          reason: 'saleItems');
      expect(await rowCount(db.select(db.saleItemBatches).get()), 0,
          reason: 'saleItemBatches');
      expect(await rowCount(db.select(db.payments).get()), 0,
          reason: 'payments');
      expect(await rowCount(db.select(db.inventoryTransactions).get()), 0,
          reason: 'inventoryTransactions');

      // (e) Stock untouched.
      expect(
        await batchDao.getTotalAvailableStock(pharmacyId, medicineId),
        50.0,
      );

      // (f)-(g) Prescription bookkeeping untouched.
      final after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.pending);
      expect(
        ScaledValueConverter.storageToQuantity(
          after.items.first.item.quantityDispensed,
        ),
        0.0,
      );
    },
  );

  test(
    'Partial dispense, then dispensing the remainder completes it',
    () async {
      final rx = await createRx(medicineId, 10.0);

      final firstSale = await dispense(prescriptionService, rx, 4.0, 100000.0);
      expect(
        ScaledValueConverter.storageToMoney(firstSale.sale.total),
        100000.0,
      );

      var after = await prescriptionDao.getById(rx.prescription.id);
      expect(
        after!.prescription.status,
        PrescriptionStatus.partiallyDispensed,
      );
      expect(
        ScaledValueConverter.storageToQuantity(
          after.items.first.item.quantityDispensed,
        ),
        4.0,
      );
      expect(
        await batchDao.getTotalAvailableStock(pharmacyId, medicineId),
        46.0,
      );

      final secondSale =
          await dispense(prescriptionService, rx, 6.0, 150000.0);
      expect(
        ScaledValueConverter.storageToMoney(secondSale.sale.total),
        150000.0,
      );

      after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.dispensed);
      expect(
        ScaledValueConverter.storageToQuantity(
          after.items.first.item.quantityDispensed,
        ),
        10.0,
      );
      expect(
        await batchDao.getTotalAvailableStock(pharmacyId, medicineId),
        40.0,
      );
      expect(await rowCount(db.select(db.sales).get()), 2);
    },
  );

  test('Full dispense in a single call', () async {
    final rx = await createRx(medicineId, 10.0);

    final sale = await dispense(prescriptionService, rx, 10.0, 250000.0);
    expect(ScaledValueConverter.storageToMoney(sale.sale.total), 250000.0);

    final after = await prescriptionDao.getById(rx.prescription.id);
    expect(after!.prescription.status, PrescriptionStatus.dispensed);
    expect(
      ScaledValueConverter.storageToQuantity(
        after.items.first.item.quantityDispensed,
      ),
      10.0,
    );
    expect(
      await batchDao.getTotalAvailableStock(pharmacyId, medicineId),
      40.0,
    );
    expect(await rowCount(db.select(db.sales).get()), 1);
  });

  test(
    'Insufficient stock: dispense throws and leaves zero partial state',
    () async {
      final rx = await createRx(lowStockMedicineId, 10.0);

      await expectLater(
        dispense(prescriptionService, rx, 10.0, 250000.0),
        throwsA(isA<InsufficientStockException>()),
      );

      expect(await rowCount(db.select(db.sales).get()), 0);
      expect(await rowCount(db.select(db.saleItems).get()), 0);
      expect(await rowCount(db.select(db.payments).get()), 0);
      expect(await rowCount(db.select(db.inventoryTransactions).get()), 0);
      expect(
        await batchDao.getTotalAvailableStock(
          pharmacyId,
          lowStockMedicineId,
        ),
        5.0,
      );

      final after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.pending);
      expect(
        ScaledValueConverter.storageToQuantity(
          after.items.first.item.quantityDispensed,
        ),
        0.0,
      );
    },
  );

  test(
    'Repeated dispense after a full dispense throws (status guard)',
    () async {
      final rx = await createRx(medicineId, 10.0);
      await dispense(prescriptionService, rx, 10.0, 250000.0);

      await expectLater(
        dispense(prescriptionService, rx, 1.0, 25000.0),
        throwsA(isA<BusinessLogicException>()),
      );

      expect(await rowCount(db.select(db.sales).get()), 1);
      expect(
        await batchDao.getTotalAvailableStock(pharmacyId, medicineId),
        40.0,
      );
    },
  );

  test(
    'Over-dispense in one request throws ValidationException, no partial state',
    () async {
      final rx = await createRx(medicineId, 10.0);

      await expectLater(
        dispense(prescriptionService, rx, 11.0, 275000.0),
        throwsA(isA<ValidationException>()),
      );

      expect(await rowCount(db.select(db.sales).get()), 0);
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
    },
  );

  test(
    'Concurrent dispense of the same prescription: exactly one succeeds',
    () async {
      final rx = await createRx(medicineId, 10.0);

      Future<Object?> attempt() async {
        try {
          return await dispense(prescriptionService, rx, 10.0, 250000.0);
        } catch (e) {
          return e;
        }
      }

      final outcomes = await Future.wait([attempt(), attempt()]);

      final successes = outcomes.whereType<SaleWithDetails>().length;
      expect(successes, 1, reason: 'exactly one dispense may succeed');
      expect(
        outcomes.where((o) => o is! SaleWithDetails).length,
        1,
        reason: 'the other dispense must fail',
      );

      final after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.dispensed);
      expect(
        ScaledValueConverter.storageToQuantity(
          after.items.first.item.quantityDispensed,
        ),
        10.0,
      );
      expect(
        await batchDao.getTotalAvailableStock(pharmacyId, medicineId),
        40.0,
      );
      expect(await rowCount(db.select(db.sales).get()), 1);
    },
  );
}
