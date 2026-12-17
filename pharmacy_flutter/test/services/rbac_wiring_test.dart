import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/storage_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/patient_dao.dart';
import 'package:pharmacy_flutter/data/daos/prescription_dao.dart';
import 'package:pharmacy_flutter/data/daos/purchase_dao.dart';
import 'package:pharmacy_flutter/data/daos/report_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/daos/supplier_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/export_service.dart';
import 'package:pharmacy_flutter/services/inventory_service.dart';
import 'package:pharmacy_flutter/services/prescription_service.dart';
import 'package:pharmacy_flutter/services/purchase_service.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';
import '../support/sales_pin_test_helper.dart';

/// Service-layer RBAC wiring: the permission matrix is enforced inside the
/// real services (not just the UI), for both roles, and forged or inactive
/// actor ids are rejected before any mutation happens.
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late BatchDao batchDao;
  late SaleService saleService;
  late PrescriptionService prescriptionService;
  late PurchaseService purchaseService;
  late InventoryService inventoryService;
  late ExportService exportService;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final inactiveId = UuidGenerator.v4();
  final patientId = UuidGenerator.v4();
  final supplierId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();
  late String batchId;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    batchDao = BatchDao(db);
    final saleDao = SaleDao(db);
    final inventoryDao = InventoryDao(db);
    final prescriptionDao = PrescriptionDao(db);
    final purchaseDao = PurchaseDao(db);

    saleService = SaleService(db, saleDao, batchDao, inventoryDao);
    prescriptionService = PrescriptionService(db, prescriptionDao, saleService);
    purchaseService = PurchaseService(db, purchaseDao, batchDao, inventoryDao);
    inventoryService = InventoryService(db, batchDao, inventoryDao);
    exportService = ExportService(AuthorizationService(authDao));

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
        name: const drift.Value('Admin'),
        username: const drift.Value('admin'),
        passwordHash: const drift.Value('hash'),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(pharmacistId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(pharmacistRole.id),
        name: const drift.Value('Pharmacist'),
        username: const drift.Value('pharmacist'),
        passwordHash: const drift.Value('hash'),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(inactiveId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(pharmacistRole.id),
        name: const drift.Value('Inactive'),
        username: const drift.Value('inactive'),
        passwordHash: const drift.Value('hash'),
        isActive: const drift.Value(false),
      ),
    );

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
    await SupplierDao(db).insert(
      SuppliersCompanion(
        id: drift.Value(supplierId),
        pharmacyId: drift.Value(pharmacyId),
        name: const drift.Value('PT Supplier'),
      ),
    );
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('Analgesik'),
          ),
        );
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(medicineId),
            pharmacyId: drift.Value(pharmacyId),
            categoryId: drift.Value(categoryId),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(10000.0),
            ),
          ),
        );

    final batch = await batchDao.insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: const drift.Value('BATCH-001'),
        expiryDate: drift.Value(
          dateToExpiryString(DateTime.now().add(const Duration(days: 180))),
        ),
        purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(7000.0)),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(50.0),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(50.0),
        ),
      ),
    );
    batchId = batch.id;
  });

  tearDown(() async {
    await db.close();
  });

  SaleCartItemInput cartItem(double qty) => SaleCartItemInput(
    medicineId: medicineId,
    medicineName: 'Paracetamol 500mg',
    quantity: qty,
    unitPrice: 10000.0,
  );

  group('pharmacist CAN perform operational workflows', () {
    test('POS sale', () async {
      final sale = await saleService.createSale(
        pharmacyId: pharmacyId,
        salesPin: SalesPinTestHelper.secondPin,
        items: [cartItem(2)],
        payment: const SalePaymentInput(
          method: PaymentMethod.cash,
          amount: 20000.0,
        ),
      );
      expect(ScaledValueConverter.storageToMoney(sale.sale.total), 20000.0);
    });

    test('create prescription and dispense it (atomic Item 3 path)', () async {
      final rx = await prescriptionService.createPrescription(
        pharmacyId: pharmacyId,
        patientId: patientId,
        createdById: pharmacistId,
        prescriberName: 'dr. Budi',
        prescriptionDate: DateTime.now(),
        items: [
          CreatePrescriptionItemInput(
            medicineId: medicineId,
            quantityPrescribed: 10.0,
          ),
        ],
      );
      final sale = await prescriptionService.dispensePrescription(
        prescriptionId: rx.prescription.id,
        pharmacyId: pharmacyId,
        salesPin: SalesPinTestHelper.secondPin,
        itemsToDispense: [
          DispenseItemInput(
            prescriptionItemId: rx.items.first.item.id,
            quantityToDispense: 10.0,
          ),
        ],
        payment: const SalePaymentInput(
          method: PaymentMethod.cash,
          amount: 100000.0,
        ),
      );
      expect(ScaledValueConverter.storageToMoney(sale.sale.total), 100000.0);
      final stock = await batchDao.getTotalAvailableStock(
        pharmacyId,
        medicineId,
      );
      expect(stock, 40.0);
    });

    test('create purchase order and receive goods', () async {
      final po = await purchaseService.createPurchaseOrder(
        pharmacyId: pharmacyId,
        supplierId: supplierId,
        createdById: pharmacistId,
        items: [
          CreatePurchaseItemInput(
            medicineId: medicineId,
            orderedQuantity: 20.0,
            unitCost: 8000.0,
          ),
        ],
      );
      await purchaseService.receiveGoods(
        purchaseId: po.purchase.id,
        pharmacyId: pharmacyId,
        receiptNumber: 'SJ-001',
        receivedById: pharmacistId,
        items: [
          ReceiveItemInput(
            purchaseItemId: po.items.first.item.id,
            medicineId: medicineId,
            batchNumber: 'BATCH-002',
            expiryDate: DateTime.now().add(const Duration(days: 365)),
            quantityReceived: 20.0,
            unitCost: 8000.0,
          ),
        ],
      );
      final stock = await batchDao.getTotalAvailableStock(
        pharmacyId,
        medicineId,
      );
      expect(stock, 70.0); // 50 seeded + 20 received
    });

    test('adjust stock', () async {
      await inventoryService.adjustStock(
        pharmacyId: pharmacyId,
        medicineId: medicineId,
        batchId: batchId,
        newPhysicalQuantity: 45.0,
        type: InventoryTransactionType.adjustment,
        reason: 'Stock opname',
        userId: pharmacistId,
      );
      final batch = await batchDao.getById(batchId);
      expect(
        ScaledValueConverter.storageToQuantity(batch!.currentQuantity),
        45.0,
      );
    });

    test('export sales report (Excel) and receipt (PDF)', () async {
      final bytes = await exportService.generateSalesReportExcel(
        summary: const SalesFinancialSummary(
          grossSales: 0,
          totalDiscount: 0,
          totalTax: 0,
          netSales: 0,
          totalCogs: 0,
          grossProfit: 0,
          grossMarginPercentage: 0,
          totalTransactions: 0,
        ),
        topSelling: const [],
        sales: const [],
        requestedById: pharmacistId,
        loc: AppLocalizations(const Locale('en')),
      );
      expect(bytes, isNotEmpty);

      final sale = await saleService.createSale(
        pharmacyId: pharmacyId,
        salesPin: SalesPinTestHelper.secondPin,
        items: [cartItem(1)],
        payment: const SalePaymentInput(
          method: PaymentMethod.cash,
          amount: 10000.0,
        ),
      );
      final pdf = await exportService.generateReceiptPdf(
        sale,
        'Apotek Sehat',
        requestedById: pharmacistId,
        loc: AppLocalizations(const Locale('en')),
      );
      expect(pdf.length, greaterThan(100));
    });
  });

  group('admin CAN perform operational workflows', () {
    test('POS sale as admin', () async {
      final sale = await saleService.createSale(
        pharmacyId: pharmacyId,
        salesPin: SalesPinTestHelper.defaultPin,
        items: [cartItem(1)],
        payment: const SalePaymentInput(
          method: PaymentMethod.cash,
          amount: 10000.0,
        ),
      );
      expect(ScaledValueConverter.storageToMoney(sale.sale.total), 10000.0);
    });
  });

  group('forged and inactive actors are rejected by the services', () {
    test(
      'createSale rejects a nonexistent soldById and writes nothing',
      () async {
        // Feature D translation: a forged actor id is now a PIN
        // that belongs to no user — verification fails generically
        // before any write, exactly what this test pins.
        await expectLater(
          saleService.createSale(
            pharmacyId: pharmacyId,
            salesPin: SalesPinTestHelper.unmatchedPin,
            items: [cartItem(1)],
            payment: const SalePaymentInput(
              method: PaymentMethod.cash,
              amount: 10000.0,
            ),
          ),
          throwsA(isA<AuthorizationException>()),
        );
        final stock = await batchDao.getTotalAvailableStock(
          pharmacyId,
          medicineId,
        );
        expect(stock, 50.0);
      },
    );

    test('createSale rejects an inactive user', () async {
      await expectLater(
        saleService.createSale(
          pharmacyId: pharmacyId,
          salesPin: '9999',
          items: [cartItem(1)],
          payment: const SalePaymentInput(
            method: PaymentMethod.cash,
            amount: 10000.0,
          ),
        ),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('dispense rejects a forged dispensedById', () async {
      final rx = await prescriptionService.createPrescription(
        pharmacyId: pharmacyId,
        patientId: patientId,
        createdById: pharmacistId,
        prescriberName: 'dr. Budi',
        prescriptionDate: DateTime.now(),
        items: [
          CreatePrescriptionItemInput(
            medicineId: medicineId,
            quantityPrescribed: 5.0,
          ),
        ],
      );
      await expectLater(
        prescriptionService.dispensePrescription(
          prescriptionId: rx.prescription.id,
          pharmacyId: pharmacyId,
          salesPin: SalesPinTestHelper.unmatchedPin,
          itemsToDispense: [
            DispenseItemInput(
              prescriptionItemId: rx.items.first.item.id,
              quantityToDispense: 5.0,
            ),
          ],
          payment: const SalePaymentInput(
            method: PaymentMethod.cash,
            amount: 50000.0,
          ),
        ),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('createPrescription rejects a forged createdById', () async {
      await expectLater(
        prescriptionService.createPrescription(
          pharmacyId: pharmacyId,
          patientId: patientId,
          createdById: UuidGenerator.v4(),
          prescriberName: 'dr. Budi',
          prescriptionDate: DateTime.now(),
          items: [
            CreatePrescriptionItemInput(
              medicineId: medicineId,
              quantityPrescribed: 5.0,
            ),
          ],
        ),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('purchase create/receive reject forged actor ids', () async {
      await expectLater(
        purchaseService.createPurchaseOrder(
          pharmacyId: pharmacyId,
          supplierId: supplierId,
          createdById: UuidGenerator.v4(),
          items: [
            CreatePurchaseItemInput(
              medicineId: medicineId,
              orderedQuantity: 5.0,
              unitCost: 8000.0,
            ),
          ],
        ),
        throwsA(isA<AuthorizationException>()),
      );

      final po = await purchaseService.createPurchaseOrder(
        pharmacyId: pharmacyId,
        supplierId: supplierId,
        createdById: pharmacistId,
        items: [
          CreatePurchaseItemInput(
            medicineId: medicineId,
            orderedQuantity: 5.0,
            unitCost: 8000.0,
          ),
        ],
      );
      await expectLater(
        purchaseService.receiveGoods(
          purchaseId: po.purchase.id,
          pharmacyId: pharmacyId,
          receiptNumber: 'SJ-FORGED',
          receivedById: UuidGenerator.v4(),
          items: [
            ReceiveItemInput(
              purchaseItemId: po.items.first.item.id,
              medicineId: medicineId,
              batchNumber: 'BATCH-F',
              expiryDate: DateTime.now().add(const Duration(days: 90)),
              quantityReceived: 5.0,
              unitCost: 8000.0,
            ),
          ],
        ),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('adjustStock rejects forged and inactive actors', () async {
      await expectLater(
        inventoryService.adjustStock(
          pharmacyId: pharmacyId,
          medicineId: medicineId,
          batchId: batchId,
          newPhysicalQuantity: 1.0,
          type: InventoryTransactionType.adjustment,
          reason: 'Forged',
          userId: UuidGenerator.v4(),
        ),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        inventoryService.adjustStock(
          pharmacyId: pharmacyId,
          medicineId: medicineId,
          batchId: batchId,
          newPhysicalQuantity: 1.0,
          type: InventoryTransactionType.adjustment,
          reason: 'Inactive',
          userId: inactiveId,
        ),
        throwsA(isA<AuthorizationException>()),
      );
      final batch = await batchDao.getById(batchId);
      expect(
        ScaledValueConverter.storageToQuantity(batch!.currentQuantity),
        50.0,
      );
    });

    test('exports reject forged actors', () async {
      await expectLater(
        exportService.generateSalesReportExcel(
          summary: const SalesFinancialSummary(
            grossSales: 0,
            totalDiscount: 0,
            totalTax: 0,
            netSales: 0,
            totalCogs: 0,
            grossProfit: 0,
            grossMarginPercentage: 0,
            totalTransactions: 0,
          ),
          topSelling: const [],
          sales: const [],
          requestedById: UuidGenerator.v4(),
          loc: AppLocalizations(const Locale('en')),
        ),
        throwsA(isA<AuthorizationException>()),
      );
    });
  });
}
