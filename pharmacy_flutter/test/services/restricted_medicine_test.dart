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
import 'package:pharmacy_flutter/services/sale_service.dart';
import '../support/sales_pin_test_helper.dart';

/// Item 2: prescription-only and controlled medicines must not leave
/// through ordinary POS checkout (SaleService.createSale), while
/// prescription-authorized dispensing (dispensePrescription ->
/// createSaleInTransaction) keeps working against valid prescriptions.
void main() {
  late AppDatabase db;
  late BatchDao batchDao;
  late PrescriptionDao prescriptionDao;
  late SaleService saleService;
  late PrescriptionService prescriptionService;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final inactiveId = UuidGenerator.v4();
  final patientId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();

  final otcId = UuidGenerator.v4();
  final rxId = UuidGenerator.v4();
  final ctrlId = UuidGenerator.v4();

  const otcPrice = 10000.0;
  const rxPrice = 15000.0;
  const ctrlPrice = 20000.0;
  const initialStock = 50.0;

  Future<void> seedMedicine(
    String id,
    String name,
    double price,
    ControlledStatus status,
    String batchNumber,
  ) async {
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(id),
            pharmacyId: drift.Value(pharmacyId),
            categoryId: drift.Value(categoryId),
            name: drift.Value(name),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            prescriptionStatus: drift.Value(status),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(price),
            ),
          ),
        );
    await batchDao.insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(id),
        batchNumber: drift.Value(batchNumber),
        expiryDate: drift.Value(
          dateToExpiryString(DateTime.now().add(const Duration(days: 180))),
        ),
        purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(5000.0)),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(initialStock),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(initialStock),
        ),
      ),
    );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final authDao = AuthDao(db);
    batchDao = BatchDao(db);
    prescriptionDao = PrescriptionDao(db);
    saleService = SaleService(db, SaleDao(db), batchDao, InventoryDao(db));
    prescriptionService = PrescriptionService(db, prescriptionDao, saleService);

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
    Future<void> seedUser(
      String id,
      String username,
      Role role, {
      bool active = true,
    }) => authDao.insertUser(
      UsersCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(role.id),
        name: drift.Value(username),
        username: drift.Value(username),
        passwordHash: const drift.Value('hash'),
        isActive: drift.Value(active),
      ),
    );
    await seedUser(adminId, 'admin', adminRole);
    await seedUser(pharmacistId, 'pharmacist', pharmacistRole);
    await seedUser(inactiveId, 'inactive', pharmacistRole, active: false);

    // Feature D: sellers authorize with PINs — distinct per user so
    // verification attributes each sale to its actual authorizer.
    // The inactive user's PIN can never authorize (verification
    // only matches active users).
    await SalesPinTestHelper.setPin(db, adminId);
    await SalesPinTestHelper.setPin(db, pharmacistId, pin: SalesPinTestHelper.secondPin);
    await SalesPinTestHelper.setPin(db, inactiveId, pin: '9999');

    await PatientDao(db).insert(
      PatientsCompanion(
        id: drift.Value(patientId),
        pharmacyId: drift.Value(pharmacyId),
        patientNumber: const drift.Value('RM-001'),
        firstName: const drift.Value('Ahmad'),
        lastName: const drift.Value('Subarjo'),
      ),
    );
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('Umum'),
          ),
        );

    await seedMedicine(
      otcId,
      'Paracetamol 500mg',
      otcPrice,
      ControlledStatus.otc,
      'B-OTC',
    );
    await seedMedicine(
      rxId,
      'Amoxicillin 500mg',
      rxPrice,
      ControlledStatus.prescription,
      'B-RX',
    );
    await seedMedicine(
      ctrlId,
      'Tramadol 50mg',
      ctrlPrice,
      ControlledStatus.controlled,
      'B-CTRL',
    );
  });

  tearDown(() async {
    await db.close();
  });

  SaleCartItemInput cart(String id, String name, double price, double qty) =>
      SaleCartItemInput(
        medicineId: id,
        medicineName: name,
        quantity: qty,
        unitPrice: price,
      );

  SalePaymentInput pay(double amount) =>
      SalePaymentInput(method: PaymentMethod.cash, amount: amount);

  Future<double> stockOf(String medicineId) =>
      batchDao.getTotalAvailableStock(pharmacyId, medicineId);

  Future<int> rowCount(String table) async {
    final row = await db
        .customSelect('SELECT COUNT(*) AS c FROM $table;')
        .getSingle();
    return row.data['c'] as int;
  }

  Future<List<AuditLog>> blockedAudits() => (db.select(
    db.auditLogs,
  )..where((t) => t.action.equals('sale.restricted_medicine_blocked'))).get();

  Future<PrescriptionWithDetails> createRx(String medicineId, double qty) {
    return prescriptionService.createPrescription(
      pharmacyId: pharmacyId,
      patientId: patientId,
      createdById: pharmacistId,
      prescriberName: 'dr. Budi',
      prescriptionDate: DateTime.now(),
      items: [
        CreatePrescriptionItemInput(
          medicineId: medicineId,
          quantityPrescribed: qty,
        ),
      ],
    );
  }

  Future<void> dispense(
    PrescriptionWithDetails rx,
    double qty,
    double unitPrice,
  ) {
    return prescriptionService.dispensePrescription(
      prescriptionId: rx.prescription.id,
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.secondPin,
      itemsToDispense: [
        DispenseItemInput(
          prescriptionItemId: rx.items.first.item.id,
          quantityToDispense: qty,
        ),
      ],
      payment: pay(unitPrice * qty),
    );
  }

  group('POS restriction (createSale)', () {
    test('prescription-only medicine is rejected, audited, no state', () async {
      await expectLater(
        saleService.createSale(
          pharmacyId: pharmacyId,
          salesPin: SalesPinTestHelper.secondPin,
          items: [cart(rxId, 'Amoxicillin 500mg', rxPrice, 1)],
          payment: pay(rxPrice),
        ),
        throwsA(isA<RestrictedMedicineException>()),
      );
      expect(await rowCount('sales'), 0);
      expect(await rowCount('sale_items'), 0);
      expect(await rowCount('payments'), 0);
      expect(await stockOf(rxId), initialStock);

      final audits = await blockedAudits();
      expect(audits, hasLength(1));
      expect(audits.single.actorId, pharmacistId);
      expect(audits.single.pharmacyId, pharmacyId);
      expect(audits.single.newValues, contains('Amoxicillin 500mg'));
      expect(audits.single.newValues, contains('prescription'));
    });

    test('controlled medicine is rejected for admin too', () async {
      await expectLater(
        saleService.createSale(
          pharmacyId: pharmacyId,
          salesPin: SalesPinTestHelper.defaultPin,
          items: [cart(ctrlId, 'Tramadol 50mg', ctrlPrice, 2)],
          payment: pay(ctrlPrice * 2),
        ),
        throwsA(isA<RestrictedMedicineException>()),
      );
      expect(await rowCount('sales'), 0);
      expect(await stockOf(ctrlId), initialStock);
      expect(await blockedAudits(), hasLength(1));
    });

    test('ordinary OTC medicine remains sellable', () async {
      final sale = await saleService.createSale(
        pharmacyId: pharmacyId,
        salesPin: SalesPinTestHelper.secondPin,
        items: [cart(otcId, 'Paracetamol 500mg', otcPrice, 3)],
        payment: pay(otcPrice * 3),
      );
      expect(ScaledValueConverter.storageToMoney(sale.sale.total), 30000.0);
      expect(await stockOf(otcId), initialStock - 3);
      expect(await blockedAudits(), isEmpty);
    });

    test('mixed cart is rejected as a whole, OTC stock untouched', () async {
      await expectLater(
        saleService.createSale(
          pharmacyId: pharmacyId,
          salesPin: SalesPinTestHelper.secondPin,
          items: [
            cart(otcId, 'Paracetamol 500mg', otcPrice, 1),
            cart(ctrlId, 'Tramadol 50mg', ctrlPrice, 1),
          ],
          payment: pay(otcPrice + ctrlPrice),
        ),
        throwsA(isA<RestrictedMedicineException>()),
      );
      expect(await rowCount('sales'), 0);
      expect(await rowCount('sale_items'), 0);
      expect(await stockOf(otcId), initialStock);
      expect(await stockOf(ctrlId), initialStock);
    });

    test('RBAC guard fires before the restriction for forged actors', () async {
      await expectLater(
        saleService.createSale(
          pharmacyId: pharmacyId,
          salesPin: SalesPinTestHelper.unmatchedPin,
          items: [cart(rxId, 'Amoxicillin 500mg', rxPrice, 1)],
          payment: pay(rxPrice),
        ),
        throwsA(isA<AuthorizationException>()),
      );
      expect(await blockedAudits(), isEmpty);
      expect(await rowCount('sales'), 0);
    });

    test(
      'RBAC guard fires before the restriction for inactive actors',
      () async {
        await expectLater(
          saleService.createSale(
            pharmacyId: pharmacyId,
            salesPin: '9999',
            items: [cart(rxId, 'Amoxicillin 500mg', rxPrice, 1)],
            payment: pay(rxPrice),
          ),
          throwsA(isA<AuthorizationException>()),
        );
        expect(await blockedAudits(), isEmpty);
      },
    );
  });

  group('prescription-authorized dispensing still works', () {
    test('full dispense of a prescription-only medicine succeeds', () async {
      final rx = await createRx(rxId, 5);
      await dispense(rx, 5, rxPrice);
      expect(await stockOf(rxId), initialStock - 5);
      final after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.dispensed);
    });

    test('partial then remaining dispense of a controlled medicine', () async {
      final rx = await createRx(ctrlId, 10);
      await dispense(rx, 4, ctrlPrice);
      var after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.partiallyDispensed);
      expect(await stockOf(ctrlId), initialStock - 4);

      await dispense(rx, 6, ctrlPrice);
      after = await prescriptionDao.getById(rx.prescription.id);
      expect(after!.prescription.status, PrescriptionStatus.dispensed);
      expect(await stockOf(ctrlId), initialStock - 10);
    });

    test('cancelled prescription cannot authorize dispensing', () async {
      final rx = await createRx(rxId, 5);
      await prescriptionDao.updateStatus(
        rx.prescription.id,
        PrescriptionStatus.cancelled,
      );
      await expectLater(
        dispense(rx, 5, rxPrice),
        throwsA(isA<BusinessLogicException>()),
      );
      expect(await stockOf(rxId), initialStock);
      expect(await rowCount('sales'), 0);
    });

    test('completed prescription cannot be dispensed again', () async {
      final rx = await createRx(rxId, 5);
      await dispense(rx, 5, rxPrice);
      await expectLater(
        dispense(rx, 1, rxPrice),
        throwsA(isA<BusinessLogicException>()),
      );
      expect(await stockOf(rxId), initialStock - 5);
      expect(await rowCount('sales'), 1);
    });

    test(
      'over-dispensing beyond the prescribed quantity is rejected',
      () async {
        final rx = await createRx(ctrlId, 5);
        await expectLater(
          dispense(rx, 6, ctrlPrice),
          throwsA(isA<ValidationException>()),
        );
        expect(await stockOf(ctrlId), initialStock);
        expect(await rowCount('sales'), 0);
        final after = await prescriptionDao.getById(rx.prescription.id);
        expect(after!.prescription.status, PrescriptionStatus.pending);
      },
    );
  });
}
