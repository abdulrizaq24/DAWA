import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/storage_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/category_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/medicine_dao.dart';
import 'package:pharmacy_flutter/data/daos/purchase_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/daos/supplier_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/master_data_service.dart';
import 'package:pharmacy_flutter/services/purchase_service.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';
import '../support/sales_pin_test_helper.dart';

/// Completion Phase D: master-data management (medicines, categories,
/// suppliers) through MasterDataService — RBAC for both roles, validation,
/// in-transaction audit, no hard deletion, history preservation, and the
/// guarantee that POS restricted-medicine enforcement follows the CURRENT
/// classification after edits.
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late MedicineDao medicineDao;
  late CategoryDao categoryDao;
  late SupplierDao supplierDao;
  late BatchDao batchDao;
  late PurchaseDao purchaseDao;
  late MasterDataService service;
  late SaleService saleService;
  late PurchaseService purchaseService;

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
    supplierDao = SupplierDao(db);
    batchDao = BatchDao(db);
    purchaseDao = PurchaseDao(db);
    service = MasterDataService(
      db,
      authDao,
      medicineDao,
      categoryDao,
      supplierDao,
      AuditDao(db),
    );
    saleService = SaleService(db, SaleDao(db), batchDao, InventoryDao(db));
    purchaseService = PurchaseService(
      db,
      purchaseDao,
      batchDao,
      InventoryDao(db),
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

    // Feature D: the selling user authorizes sales with a PIN.
    // Direct hash write: this fixture asserts on total audit
    // row counts, so its audit baseline must stay empty.
    await SalesPinTestHelper.setPinDirect(db, adminId);
  });

  tearDown(() async {
    await db.close();
  });

  // ---------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------

  Future<List<AuditLog>> audits(String action) =>
      (db.select(db.auditLogs)..where((t) => t.action.equals(action))).get();

  Future<int> rowCount(String table) async {
    final row = await db
        .customSelect('SELECT COUNT(*) AS c FROM $table;')
        .getSingle();
    return row.data['c'] as int;
  }

  MedicineInput medInput({
    required String categoryId,
    String name = 'Paracetamol 500mg',
    double sellingPrice = 100.0,
    double reorderLevel = 5.0,
    ControlledStatus status = ControlledStatus.otc,
  }) => MedicineInput(
    name: name,
    dosageForm: 'Tablet',
    baseUnit: 'Strip',
    categoryId: categoryId,
    prescriptionStatus: status,
    sellingPrice: sellingPrice,
    reorderLevel: reorderLevel,
  );

  Future<Category> seedCategory(
    String actor,
    String name, {
    String pharmacy = '',
  }) async {
    if (pharmacy.isEmpty || pharmacy == pharmacyId) {
      return service.createCategory(actor, CategoryInput(name: name));
    }
    // Direct insert for fixtures belonging to the other pharmacy.
    final id = UuidGenerator.v4();
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion(
            id: drift.Value(id),
            pharmacyId: drift.Value(pharmacy),
            name: drift.Value(name),
          ),
        );
    return (await categoryDao.getById(id))!;
  }

  Future<void> seedBatch(String medicineId, double qty) async {
    await batchDao.insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: drift.Value('B-${medicineId.substring(0, 6)}'),
        expiryDate: drift.Value(
          dateToExpiryString(DateTime.now().add(const Duration(days: 180))),
        ),
        purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(50.0)),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(qty),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(qty),
        ),
      ),
    );
  }

  Future<void> posSale(String medicineId, String name, double price) {
    return saleService.createSale(
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      items: [
        SaleCartItemInput(
          medicineId: medicineId,
          medicineName: name,
          quantity: 1,
          unitPrice: price,
        ),
      ],
      payment: SalePaymentInput(method: PaymentMethod.cash, amount: price),
    );
  }

  // ---------------------------------------------------------------------
  // Medicines
  // ---------------------------------------------------------------------

  group('medicines', () {
    test('pharmacist creates a medicine; audit identifies the actor', () async {
      final category = await seedCategory(adminId, 'Analgesik');
      final created = await service.createMedicine(
        pharmacistId,
        medInput(categoryId: category.id, sellingPrice: 125.5),
      );

      expect(created.pharmacyId, pharmacyId);
      expect(created.isActive, isTrue);
      expect(
        created.sellingPrice,
        ScaledValueConverter.moneyToStorage(125.5),
      );
      expect(created.reorderLevel, ScaledValueConverter.quantityToStorage(5));

      final rows = await audits('medicine.created');
      expect(rows, hasLength(1));
      expect(rows.single.actorId, pharmacistId);
      expect(rows.single.entityType, 'medicine');
      expect(rows.single.entityId, created.id);
    });

    test('edit updates fields and audits classification old/new', () async {
      final category = await seedCategory(adminId, 'Analgesik');
      final created = await service.createMedicine(
        adminId,
        medInput(categoryId: category.id),
      );

      final updated = await service.updateMedicine(
        adminId,
        created.id,
        medInput(
          categoryId: category.id,
          name: 'Paracetamol Forte',
          sellingPrice: 250.0,
          reorderLevel: 12.5,
          status: ControlledStatus.controlled,
        ),
      );

      expect(updated.name, 'Paracetamol Forte');
      // Automatic Selling Price (§8): a catalogue edit no longer
      // moves the price — the input's 250.0 is validated but NOT
      // applied; the stored price stays at the creation value
      // (the medInput default, 100.0 → storage 10000).
      expect(
        updated.sellingPrice,
        ScaledValueConverter.moneyToStorage(100),
      );
      expect(
        updated.reorderLevel,
        ScaledValueConverter.quantityToStorage(12.5),
      );
      expect(updated.prescriptionStatus, ControlledStatus.controlled);
      expect(updated.pharmacyId, pharmacyId);
      expect(updated.createdAt, created.createdAt);
      expect(updated.isActive, isTrue);

      final rows = await audits('medicine.updated');
      expect(rows, hasLength(1));
      expect(rows.single.oldValues, contains('"prescriptionStatus":"otc"'));
      expect(
        rows.single.newValues,
        contains('"prescriptionStatus":"controlled"'),
      );
    });

    test('negative selling price is rejected on create and update', () async {
      final category = await seedCategory(adminId, 'Analgesik');
      await expectLater(
        service.createMedicine(
          adminId,
          medInput(categoryId: category.id, sellingPrice: -1),
        ),
        throwsA(isA<ValidationException>()),
      );
      expect(await rowCount('medicines'), 0);
      expect(await audits('medicine.created'), isEmpty);

      final created = await service.createMedicine(
        adminId,
        medInput(categoryId: category.id),
      );
      await expectLater(
        service.updateMedicine(
          adminId,
          created.id,
          medInput(categoryId: category.id, sellingPrice: -0.01),
        ),
        throwsA(isA<ValidationException>()),
      );
      final row = await medicineDao.getById(created.id);
      expect(row!.medicine.sellingPrice, created.sellingPrice);
      expect(await audits('medicine.updated'), isEmpty);
    });

    test('negative reorder level and excess precision are rejected', () async {
      final category = await seedCategory(adminId, 'Analgesik');
      await expectLater(
        service.createMedicine(
          adminId,
          medInput(categoryId: category.id, reorderLevel: -2),
        ),
        throwsA(isA<ValidationException>()),
      );
      // 10.999 cannot be represented exactly at the ×100 money scale.
      await expectLater(
        service.createMedicine(
          adminId,
          medInput(categoryId: category.id, sellingPrice: 10.999),
        ),
        throwsA(isA<ValidationException>()),
      );
      expect(await rowCount('medicines'), 0);
    });

    test('empty medicine name is rejected', () async {
      final category = await seedCategory(adminId, 'Analgesik');
      await expectLater(
        service.createMedicine(
          adminId,
          medInput(categoryId: category.id, name: '   '),
        ),
        throwsA(isA<ValidationException>()),
      );
      expect(await rowCount('medicines'), 0);
    });

    test('invalid category references are rejected', () async {
      // Nonexistent category.
      await expectLater(
        service.createMedicine(
          adminId,
          medInput(categoryId: UuidGenerator.v4()),
        ),
        throwsA(isA<ValidationException>()),
      );

      // Another pharmacy's category.
      final foreign = await seedCategory(
        otherAdminId,
        'Luar',
        pharmacy: otherPharmacyId,
      );
      await expectLater(
        service.createMedicine(adminId, medInput(categoryId: foreign.id)),
        throwsA(isA<ValidationException>()),
      );

      // Inactive category.
      final category = await seedCategory(adminId, 'Analgesik');
      await service.setCategoryActive(adminId, category.id, false);
      await expectLater(
        service.createMedicine(adminId, medInput(categoryId: category.id)),
        throwsA(isA<ValidationException>()),
      );
      expect(await rowCount('medicines'), 0);
    });

    test(
      'deactivation hides the medicine from active pickers but preserves '
      'batches and sales history',
      () async {
        final category = await seedCategory(adminId, 'Analgesik');
        final created = await service.createMedicine(
          adminId,
          medInput(categoryId: category.id),
        );
        await seedBatch(created.id, 20);
        await posSale(created.id, created.name, 100.0);

        final batchesBefore = await rowCount('batches');
        final salesBefore = await rowCount('sales');
        final stockBefore = await batchDao.getTotalAvailableStock(
          pharmacyId,
          created.id,
        );

        await service.setMedicineActive(pharmacistId, created.id, false);

        final active = await medicineDao.getAll(pharmacyId);
        expect(active.map((m) => m.medicine.id), isNot(contains(created.id)));
        final all = await medicineDao.getAll(pharmacyId, activeOnly: false);
        expect(all.map((m) => m.medicine.id), contains(created.id));

        expect(await rowCount('batches'), batchesBefore);
        expect(await rowCount('sales'), salesBefore);
        expect(
          await batchDao.getTotalAvailableStock(pharmacyId, created.id),
          stockBefore,
        );
        expect(await audits('medicine.deactivated'), hasLength(1));

        await service.setMedicineActive(adminId, created.id, true);
        final activeAgain = await medicineDao.getAll(pharmacyId);
        expect(activeAgain.map((m) => m.medicine.id), contains(created.id));
        expect(await audits('medicine.activated'), hasLength(1));
      },
    );

    test(
      'POS restriction follows the CURRENT classification after edits',
      () async {
        final category = await seedCategory(adminId, 'Analgesik');
        final created = await service.createMedicine(
          adminId,
          medInput(categoryId: category.id),
        );
        await seedBatch(created.id, 50);

        // OTC: POS sale succeeds.
        await posSale(created.id, created.name, 100.0);

        // Upgrade to controlled: POS sale is now blocked.
        await service.updateMedicine(
          adminId,
          created.id,
          medInput(
            categoryId: category.id,
            status: ControlledStatus.controlled,
          ),
        );
        await expectLater(
          posSale(created.id, created.name, 100.0),
          throwsA(isA<RestrictedMedicineException>()),
        );

        // Downgrade back to OTC: POS sale succeeds again — enforcement
        // reads the classification stored NOW, never a cached value.
        await service.updateMedicine(
          adminId,
          created.id,
          medInput(categoryId: category.id, status: ControlledStatus.otc),
        );
        await posSale(created.id, created.name, 100.0);
        expect(await rowCount('sales'), 2);
      },
    );
  });

  // ---------------------------------------------------------------------
  // Categories
  // ---------------------------------------------------------------------

  group('categories', () {
    test('create, edit, deactivate, reactivate with audits', () async {
      final created = await service.createCategory(
        pharmacistId,
        const CategoryInput(name: 'Vitamin', description: 'Suplemen'),
      );
      expect(created.isActive, isTrue);
      expect(created.description, 'Suplemen');
      var rows = await audits('category.created');
      expect(rows, hasLength(1));
      expect(rows.single.actorId, pharmacistId);

      final updated = await service.updateCategory(
        adminId,
        created.id,
        const CategoryInput(name: 'Vitamin & Mineral'),
      );
      expect(updated.name, 'Vitamin & Mineral');
      expect(updated.description, isNull);
      expect(await audits('category.updated'), hasLength(1));

      await service.setCategoryActive(adminId, created.id, false);
      final deactivated = await categoryDao.getById(created.id);
      expect(deactivated!.isActive, isFalse);
      expect(await audits('category.deactivated'), hasLength(1));

      await service.setCategoryActive(adminId, created.id, true);
      final reactivated = await categoryDao.getById(created.id);
      expect(reactivated!.isActive, isTrue);
      expect(await audits('category.activated'), hasLength(1));
      rows = await audits('category.created');
      expect(rows, hasLength(1));
    });

    test('empty category name is rejected', () async {
      await expectLater(
        service.createCategory(adminId, const CategoryInput(name: '  ')),
        throwsA(isA<ValidationException>()),
      );
      expect(await rowCount('categories'), 0);
      expect(await audits('category.created'), isEmpty);
    });

    test(
      'duplicate names are rejected within a pharmacy (case/space '
      'insensitive) but allowed across pharmacies',
      () async {
        await seedCategory(adminId, 'Analgesik');
        await expectLater(
          service.createCategory(
            pharmacistId,
            const CategoryInput(name: '  ANALGESIK '),
          ),
          throwsA(isA<ValidationException>()),
        );

        // Renaming another category onto an existing name is also a clash.
        final other = await seedCategory(adminId, 'Antibiotik');
        await expectLater(
          service.updateCategory(
            adminId,
            other.id,
            const CategoryInput(name: 'analgesik'),
          ),
          throwsA(isA<ValidationException>()),
        );
        // Renaming to its own name (different case) is not a clash.
        final renamed = await service.updateCategory(
          adminId,
          other.id,
          const CategoryInput(name: 'ANTIBIOTIK'),
        );
        expect(renamed.name, 'ANTIBIOTIK');

        // Same name in a different pharmacy is fine.
        final foreign = await service.createCategory(
          otherAdminId,
          const CategoryInput(name: 'Analgesik'),
        );
        expect(foreign.pharmacyId, otherPharmacyId);
      },
    );

    test(
      'medicines keep their category reference after category deactivation',
      () async {
        final category = await seedCategory(adminId, 'Analgesik');
        final medicine = await service.createMedicine(
          adminId,
          medInput(categoryId: category.id),
        );
        await service.setCategoryActive(adminId, category.id, false);

        final found = await medicineDao.getById(medicine.id);
        expect(found!.medicine.categoryId, category.id);
        expect(found.category?.id, category.id);
        expect(found.category?.name, 'Analgesik');
      },
    );
  });

  // ---------------------------------------------------------------------
  // Suppliers
  // ---------------------------------------------------------------------

  group('suppliers', () {
    test('create, edit, deactivate, reactivate with audits', () async {
      final created = await service.createSupplier(
        pharmacistId,
        const SupplierInput(
          name: 'PT Sumber Farma',
          contactPerson: 'Budi',
          phone: '+62 812-3456',
          email: 'sales@sumber.example',
          address: 'Jl. Merdeka 1',
        ),
      );
      expect(created.isActive, isTrue);
      expect(created.email, 'sales@sumber.example');
      final createdRows = await audits('supplier.created');
      expect(createdRows, hasLength(1));
      expect(createdRows.single.actorId, pharmacistId);

      final updated = await service.updateSupplier(
        adminId,
        created.id,
        const SupplierInput(name: 'PT Sumber Farma Sejahtera'),
      );
      expect(updated.name, 'PT Sumber Farma Sejahtera');
      expect(updated.contactPerson, isNull);
      expect(await audits('supplier.updated'), hasLength(1));

      await service.setSupplierActive(adminId, created.id, false);
      expect((await supplierDao.getById(created.id))!.isActive, isFalse);
      expect(await audits('supplier.deactivated'), hasLength(1));

      await service.setSupplierActive(adminId, created.id, true);
      expect((await supplierDao.getById(created.id))!.isActive, isTrue);
      expect(await audits('supplier.activated'), hasLength(1));
    });

    test('invalid supplier input is rejected', () async {
      await expectLater(
        service.createSupplier(adminId, const SupplierInput(name: '')),
        throwsA(isA<ValidationException>()),
      );
      await expectLater(
        service.createSupplier(
          adminId,
          const SupplierInput(name: 'PT X', email: 'not-an-email'),
        ),
        throwsA(isA<ValidationException>()),
      );
      await expectLater(
        service.createSupplier(
          adminId,
          const SupplierInput(name: 'PT X', phone: 'abc'),
        ),
        throwsA(isA<ValidationException>()),
      );
      expect(await rowCount('suppliers'), 0);
      expect(await audits('supplier.created'), isEmpty);
    });

    test(
      'duplicate supplier names are rejected within a pharmacy but '
      'allowed across pharmacies',
      () async {
        await service.createSupplier(
          adminId,
          const SupplierInput(name: 'PT Sumber Farma'),
        );
        await expectLater(
          service.createSupplier(
            pharmacistId,
            const SupplierInput(name: 'pt sumber farma'),
          ),
          throwsA(isA<ValidationException>()),
        );
        final foreign = await service.createSupplier(
          otherAdminId,
          const SupplierInput(name: 'PT Sumber Farma'),
        );
        expect(foreign.pharmacyId, otherPharmacyId);
      },
    );

    test(
      'purchase-order and receipt history survive supplier edit and '
      'deactivation',
      () async {
        final supplier = await service.createSupplier(
          adminId,
          const SupplierInput(name: 'PT Sumber Farma'),
        );
        final category = await seedCategory(adminId, 'Analgesik');
        final medicine = await service.createMedicine(
          adminId,
          medInput(categoryId: category.id),
        );

        final po = await purchaseService.createPurchaseOrder(
          pharmacyId: pharmacyId,
          supplierId: supplier.id,
          createdById: adminId,
          items: [
            CreatePurchaseItemInput(
              medicineId: medicine.id,
              orderedQuantity: 10,
              unitCost: 50,
            ),
          ],
        );
        await purchaseService.receiveGoods(
          purchaseId: po.purchase.id,
          pharmacyId: pharmacyId,
          receiptNumber: 'RCV-1',
          receivedById: pharmacistId,
          items: [
            ReceiveItemInput(
              purchaseItemId: po.items.first.item.id,
              medicineId: medicine.id,
              batchNumber: 'B-PO-1',
              expiryDate: DateTime.now().add(const Duration(days: 365)),
              quantityReceived: 4,
              unitCost: 50,
            ),
          ],
        );

        final receiptsBefore = await purchaseDao.getReceiptItemsForPurchase(
          po.purchase.id,
        );
        expect(receiptsBefore, hasLength(1));
        final detailsBefore = await purchaseDao.getById(po.purchase.id);
        final orderedBefore =
            detailsBefore!.items.first.item.orderedQuantity;
        final statusBefore = detailsBefore.purchase.status;

        await service.updateSupplier(
          adminId,
          supplier.id,
          const SupplierInput(name: 'PT Sumber Farma Baru'),
        );
        await service.setSupplierActive(adminId, supplier.id, false);

        final detailsAfter = await purchaseDao.getById(po.purchase.id);
        expect(detailsAfter!.purchase.status, statusBefore);
        expect(
          detailsAfter.items.first.item.orderedQuantity,
          orderedBefore,
        );
        expect(detailsAfter.supplier.id, supplier.id);
        final receiptsAfter = await purchaseDao.getReceiptItemsForPurchase(
          po.purchase.id,
        );
        expect(receiptsAfter, hasLength(1));
        expect(receiptsAfter.single.id, receiptsBefore.single.id);
        expect(
          receiptsAfter.single.quantityReceived,
          receiptsBefore.single.quantityReceived,
        );
      },
    );
  });

  // ---------------------------------------------------------------------
  // Security
  // ---------------------------------------------------------------------

  group('security', () {
    test('unknown actor is rejected and writes nothing', () async {
      await expectLater(
        service.createCategory(
          'no-such-user',
          const CategoryInput(name: 'Analgesik'),
        ),
        throwsA(isA<AuthorizationException>()),
      );
      expect(await rowCount('categories'), 0);
      expect(await rowCount('audit_logs'), 0);
    });

    test(
      'inactive actor is rejected with no state change and no audit',
      () async {
        final category = await seedCategory(adminId, 'Analgesik');
        final medicine = await service.createMedicine(
          adminId,
          medInput(categoryId: category.id),
        );
        final auditsBefore = await rowCount('audit_logs');

        await expectLater(
          service.updateMedicine(
            inactiveId,
            medicine.id,
            medInput(categoryId: category.id, name: 'Diubah'),
          ),
          throwsA(isA<AuthorizationException>()),
        );
        await expectLater(
          service.setSupplierActive(inactiveId, 'anything', false),
          throwsA(isA<AuthorizationException>()),
        );

        final row = await medicineDao.getById(medicine.id);
        expect(row!.medicine.name, medicine.name);
        expect(await rowCount('audit_logs'), auditsBefore);
      },
    );

    test('cross-pharmacy targets are invisible to the actor', () async {
      final foreignCategory = await service.createCategory(
        otherAdminId,
        const CategoryInput(name: 'Luar'),
      );
      await expectLater(
        service.updateCategory(
          adminId,
          foreignCategory.id,
          const CategoryInput(name: 'Dibajak'),
        ),
        throwsA(isA<NotFoundException>()),
      );
      final intact = await categoryDao.getById(foreignCategory.id);
      expect(intact!.name, 'Luar');
    });
  });
}
