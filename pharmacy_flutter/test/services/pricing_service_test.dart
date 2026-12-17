import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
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
import 'package:pharmacy_flutter/services/audit_log_service.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/bulk_entry_service.dart';
import 'package:pharmacy_flutter/services/inventory_service.dart';
import 'package:pharmacy_flutter/services/pricing_service.dart';
import 'package:pharmacy_flutter/services/purchase_service.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';
import '../support/sales_pin_test_helper.dart';
import 'package:pharmacy_flutter/services/settings_service.dart';

/// Automatic Selling Price (Option A, Schema V4): the pure formula,
/// the recalculation hooks in the sale / purchase / adjustment /
/// bulk-entry transactions, markup configuration, the Admin override
/// lifecycle, historical-price immutability, and convergence under
/// adversarial operation ordering.
///
/// All money below is STORAGE (×100) and all quantities STORAGE
/// (×1000) unless a comment says otherwise. The pharmacy markup is
/// the schema default 3000 (30.00%) unless a test changes it.
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late BatchDao batchDao;
  late AuditDao auditDao;
  late PricingService pricing;
  late SaleService saleService;
  late PurchaseService purchaseService;
  late InventoryService inventoryService;
  late SettingsService settingsService;
  late BulkEntryService bulkEntryService;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final supplierId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    batchDao = BatchDao(db);
    auditDao = AuditDao(db);
    pricing = PricingService(db, authDao, auditDao);
    saleService = SaleService(db, SaleDao(db), batchDao, InventoryDao(db));
    purchaseService = PurchaseService(
      db,
      PurchaseDao(db),
      batchDao,
      InventoryDao(db),
    );
    inventoryService = InventoryService(db, batchDao, InventoryDao(db));
    settingsService = SettingsService(
      db,
      authDao,
      auditDao,
      AuthorizationService(authDao),
    );
    bulkEntryService = BulkEntryService(
      db,
      authDao,
      MedicineDao(db),
      CategoryDao(db),
      batchDao,
      InventoryDao(db),
      auditDao,
    );

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Pricing Pharmacy'),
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

    // Feature D: the selling user authorizes sales with a PIN.
    await SalesPinTestHelper.setPin(db, adminId);
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('General'),
          ),
        );
    await SupplierDao(db).insert(
      SuppliersCompanion(
        id: drift.Value(supplierId),
        pharmacyId: drift.Value(pharmacyId),
        name: const drift.Value('Supplier'),
      ),
    );
  });

  tearDown(() async {
    await db.close();
  });

  // ---------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------

  Future<Medicine> seedMedicine({
    int price = 0,
    bool override = false,
    String? name,
  }) async {
    final id = UuidGenerator.v4();
    return db
        .into(db.medicines)
        .insertReturning(
          MedicinesCompanion(
            id: drift.Value(id),
            pharmacyId: drift.Value(pharmacyId),
            categoryId: drift.Value(categoryId),
            name: drift.Value(name ?? 'Medicine $id'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(price),
            sellingPriceIsOverride: drift.Value(override),
          ),
        );
  }

  Future<Batche> addBatch(
    String medicineId, {
    required int purchasePrice,
    required int quantityStorage,
    String expiry = '2027-06-30',
    String? batchNumber,
  }) {
    return batchDao.insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: drift.Value(batchNumber ?? 'B-${UuidGenerator.v4()}'),
        expiryDate: drift.Value(expiry),
        purchasePrice: drift.Value(purchasePrice),
        receivedQuantity: drift.Value(quantityStorage),
        currentQuantity: drift.Value(quantityStorage),
        receivedAt: const drift.Value(1),
      ),
    );
  }

  Future<Medicine> storedMedicine(String medicineId) =>
      (db.select(db.medicines)..where((t) => t.id.equals(medicineId)))
          .getSingle();

  Future<int> storedPrice(String medicineId) async =>
      (await storedMedicine(medicineId)).sellingPrice;

  /// Sells [units] of [medicineId] at [unitPrice] (domain values)
  /// through the real POS path.
  Future<void> sell(String medicineId, double units, double unitPrice) {
    return saleService.createSale(
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      items: [
        SaleCartItemInput(
          medicineId: medicineId,
          medicineName: 'Medicine',
          quantity: units,
          unitPrice: unitPrice,
        ),
      ],
      payment: SalePaymentInput(
        method: PaymentMethod.cash,
        amount: units * unitPrice,
      ),
    );
  }

  /// Receives [units] of [medicineId] at [unitCost] (domain values)
  /// through a real purchase order.
  Future<void> receive(
    String medicineId,
    double units,
    double unitCost, {
    String batchNumber = 'RCV-1',
  }) async {
    final po = await purchaseService.createPurchaseOrder(
      pharmacyId: pharmacyId,
      supplierId: supplierId,
      createdById: adminId,
      items: [
        CreatePurchaseItemInput(
          medicineId: medicineId,
          orderedQuantity: units,
          unitCost: unitCost,
        ),
      ],
    );
    await purchaseService.receiveGoods(
      purchaseId: po.purchase.id,
      pharmacyId: pharmacyId,
      receiptNumber: 'RCPT-${UuidGenerator.v4()}',
      receivedById: adminId,
      items: [
        ReceiveItemInput(
          purchaseItemId: po.items.first.item.id,
          medicineId: medicineId,
          batchNumber: batchNumber,
          expiryDate: DateTime(2028, 1, 31),
          quantityReceived: units,
          unitCost: unitCost,
        ),
      ],
    );
  }

  Future<List<AuditLog>> auditsOf(String action) async {
    final rows = await db.select(db.auditLogs).get();
    return rows.where((r) => r.action == action).toList();
  }

  // ---------------------------------------------------------------------
  // Pure calculation
  // ---------------------------------------------------------------------

  group('pure calculation', () {
    test('the brief worked example yields exactly 607', () {
      // 1000 units @ 400 + 2000 units @ 500, markup 30%:
      // WAC 4.6667 -> 6.0667 -> storage 607.
      expect(
        PricingService.calculateSellingPriceStorage([
          (purchasePrice: 400, currentQuantity: 1000000),
          (purchasePrice: 500, currentQuantity: 2000000),
        ], 3000),
        607,
      );
    });

    test('single batch: cost x (1 + markup)', () {
      expect(
        PricingService.calculateSellingPriceStorage([
          (purchasePrice: 1000, currentQuantity: 5000),
        ], 3000),
        1300,
      );
    });

    test('multi-batch weighted average by quantity', () {
      // (200x1000 + 400x3000) / 4000 = 350 -> x1.3 = 455.
      expect(
        PricingService.calculateSellingPriceStorage([
          (purchasePrice: 200, currentQuantity: 1000),
          (purchasePrice: 400, currentQuantity: 3000),
        ], 3000),
        455,
      );
    });

    test('rounding is half-up at the exact .5 boundary', () {
      // 115 x 1.3 = 149.5 -> 150 (never 149).
      expect(
        PricingService.calculateSellingPriceStorage([
          (purchasePrice: 115, currentQuantity: 1000),
        ], 3000),
        150,
      );
    });

    test('zero-quantity batches are ignored; no stock means null', () {
      expect(
        PricingService.calculateSellingPriceStorage([
          (purchasePrice: 999, currentQuantity: 0),
          (purchasePrice: 100, currentQuantity: 1000),
        ], 3000),
        130,
      );
      expect(
        PricingService.calculateSellingPriceStorage([
          (purchasePrice: 999, currentQuantity: 0),
        ], 3000),
        isNull,
      );
      expect(PricingService.calculateSellingPriceStorage([], 3000), isNull);
    });

    test('markup 0 prices at cost; markup text parses and formats '
        'exactly', () {
      expect(
        PricingService.calculateSellingPriceStorage([
          (purchasePrice: 333, currentQuantity: 7000),
        ], 0),
        333,
      );
      expect(PricingService.parseMarkupPercent('12.5'), 1250);
      expect(PricingService.parseMarkupPercent('12.25'), 1225);
      expect(PricingService.parseMarkupPercent('30'), 3000);
      expect(PricingService.parseMarkupPercent('0.05'), 5);
      expect(PricingService.parseMarkupPercent('12.345'), isNull);
      expect(PricingService.parseMarkupPercent('-5'), isNull);
      expect(PricingService.parseMarkupPercent('abc'), isNull);
      expect(PricingService.formatMarkupPercent(3000), '30');
      expect(PricingService.formatMarkupPercent(3050), '30.5');
      expect(PricingService.formatMarkupPercent(1225), '12.25');
      expect(PricingService.formatMarkupPercent(5), '0.05');
    });
  });

  // ---------------------------------------------------------------------
  // Recalculation hooks
  // ---------------------------------------------------------------------

  group('recalculation on stock changes', () {
    test('partial consumption via a sale recomputes from the '
        'remaining stock', () async {
      final med = await seedMedicine(price: 1000);
      await addBatch(
        med.id,
        purchasePrice: 400,
        quantityStorage: 1000000,
        expiry: '2027-12-31',
      );
      await addBatch(
        med.id,
        purchasePrice: 500,
        quantityStorage: 2000000,
        expiry: '2027-06-30', // FEFO sells this batch first
      );

      await sell(med.id, 500, 10.0);

      // Remaining: 1000u @ 400 + 1500u @ 500 -> WAC 460 -> 598.
      expect(await storedPrice(med.id), 598);
    });

    test('depleting one batch reprices from the survivor', () async {
      final med = await seedMedicine(price: 1000);
      await addBatch(
        med.id,
        purchasePrice: 400,
        quantityStorage: 1000000,
        expiry: '2027-12-31',
      );
      await addBatch(
        med.id,
        purchasePrice: 500,
        quantityStorage: 2000000,
        expiry: '2027-06-30',
      );

      await sell(med.id, 2000, 10.0);

      // Only the 400-cost batch remains -> 400 x 1.3 = 520.
      expect(await storedPrice(med.id), 520);
    });

    test('full depletion never zeroes the price', () async {
      final med = await seedMedicine(price: 777);
      await addBatch(med.id, purchasePrice: 400, quantityStorage: 100000);

      await sell(med.id, 100, 7.77);

      expect(await storedPrice(med.id), 777);
    });

    test('expired batches still count: the formula runs over '
        'physical remaining stock', () async {
      final med = await seedMedicine(price: 1);
      await addBatch(
        med.id,
        purchasePrice: 200,
        quantityStorage: 1000000,
        expiry: '2020-01-01', // long expired, physically present
      );
      await addBatch(med.id, purchasePrice: 500, quantityStorage: 1000000);

      await db.transaction(
        () => pricing.recalculateInTransaction(
          pharmacyId: pharmacyId,
          medicineId: med.id,
        ),
      );

      // (200 + 500) / 2 = 350 -> x1.3 = 455.
      expect(await storedPrice(med.id), 455);
    });

    test('receiving goods reprices; a small expensive batch does '
        'not dominate the weighted average', () async {
      final med = await seedMedicine(price: 0);
      await receive(med.id, 100, 10.0, batchNumber: 'RCV-A');
      // 100u @ 1000 -> 1300.
      expect(await storedPrice(med.id), 1300);

      final med2 = await seedMedicine(price: 0);
      await addBatch(med2.id, purchasePrice: 400, quantityStorage: 1000000);
      await receive(med2.id, 10, 50.0, batchNumber: 'RCV-B');
      // (400x1000 + 5000x10) / 1010 = 445.54 -> x1.3 = 579.21 -> 579,
      // nowhere near the expensive batch's own 6500.
      expect(await storedPrice(med2.id), 579);
    });

    test('a stock adjustment that changes quantity reprices', () async {
      final med = await seedMedicine(price: 0);
      await addBatch(med.id, purchasePrice: 400, quantityStorage: 1000000);
      final batchB = await addBatch(
        med.id,
        purchasePrice: 600,
        quantityStorage: 1000000,
      );

      await inventoryService.adjustStock(
        pharmacyId: pharmacyId,
        medicineId: med.id,
        batchId: batchB.id,
        newPhysicalQuantity: 500,
        type: InventoryTransactionType.adjustment,
        reason: 'Stock count correction',
        userId: adminId,
      );

      // Remaining: 1000u @ 400 + 500u @ 600 -> WAC 466.67 -> 607.
      expect(await storedPrice(med.id), 607);
    });
  });

  // ---------------------------------------------------------------------
  // Markup configuration
  // ---------------------------------------------------------------------

  group('markup configuration', () {
    test('the default markup is 3000 on a new pharmacy', () async {
      final config = await settingsService.getConfiguration(adminId);
      expect(config.markupPercentX100, 3000);
    });

    test('an Admin markup change reprices every non-override '
        'medicine and audits old -> new; overrides are untouched',
        () async {
      final auto = await seedMedicine(price: 520);
      await addBatch(auto.id, purchasePrice: 400, quantityStorage: 1000000);
      final manual = await seedMedicine(price: 9999, override: true);
      await addBatch(manual.id, purchasePrice: 400, quantityStorage: 1000000);

      await settingsService.updatePharmacy(
        adminId,
        const PharmacySettingsInput(
          name: 'Pricing Pharmacy',
          markupPercentX100: 5000,
        ),
      );

      // 400 x 1.5 = 600 for the automatic medicine only.
      expect(await storedPrice(auto.id), 600);
      expect(await storedPrice(manual.id), 9999);

      final audits = await auditsOf('pharmacy.settings_updated');
      expect(audits, hasLength(1));
      final payload =
          jsonDecode(audits.single.newValues!) as Map<String, Object?>;
      expect(payload['markupPercentX100'], {'old': 3000, 'new': 5000});
    });

    test('a Pharmacist markup change is rejected by the existing '
        'settings permission', () async {
      await expectLater(
        settingsService.updatePharmacy(
          pharmacistId,
          const PharmacySettingsInput(
            name: 'Pricing Pharmacy',
            markupPercentX100: 5000,
          ),
        ),
        throwsA(isA<AuthorizationException>()),
      );
      final config = await settingsService.getConfiguration(adminId);
      expect(config.markupPercentX100, 3000);
    });

    test('invalid markup values are rejected before any write', () async {
      for (final bad in [100001, -1]) {
        await expectLater(
          settingsService.updatePharmacy(
            adminId,
            PharmacySettingsInput(
              name: 'Pricing Pharmacy',
              markupPercentX100: bad,
            ),
          ),
          throwsA(isA<ValidationException>()),
        );
      }
      final config = await settingsService.getConfiguration(adminId);
      expect(config.markupPercentX100, 3000);
      expect(await auditsOf('pharmacy.settings_updated'), isEmpty);
    });
  });

  // ---------------------------------------------------------------------
  // Override lifecycle
  // ---------------------------------------------------------------------

  group('manual override', () {
    test('override sets the price, the flag, and the audit event',
        () async {
      final med = await seedMedicine(price: 520);
      await addBatch(med.id, purchasePrice: 400, quantityStorage: 1000000);

      await pricing.overridePrice(
        actorId: adminId,
        medicineId: med.id,
        newPriceStorage: 1234,
        reason: 'Supplier promo pricing',
      );

      final stored = await storedMedicine(med.id);
      expect(stored.sellingPrice, 1234);
      expect(stored.sellingPriceIsOverride, isTrue);

      final audits = await auditsOf('medicine.price_overridden');
      expect(audits, hasLength(1));
      final payload =
          jsonDecode(audits.single.newValues!) as Map<String, Object?>;
      expect(payload['previousPrice'], 520);
      expect(payload['newPrice'], 1234);
      expect(payload['reason'], 'Supplier promo pricing');
    });

    test('an override survives receiving and selling', () async {
      final med = await seedMedicine(price: 520);
      await addBatch(med.id, purchasePrice: 400, quantityStorage: 1000000);
      await pricing.overridePrice(
        actorId: adminId,
        medicineId: med.id,
        newPriceStorage: 1234,
        reason: 'Contract price',
      );

      await receive(med.id, 500, 9.0, batchNumber: 'RCV-C');
      await sell(med.id, 100, 12.34);

      expect(await storedPrice(med.id), 1234);
    });

    test('resume automatic pricing recalculates immediately and '
        'audits the transition', () async {
      final med = await seedMedicine(price: 1234, override: true);
      await addBatch(med.id, purchasePrice: 400, quantityStorage: 1000000);

      await pricing.resumeAutomaticPricing(
        actorId: adminId,
        medicineId: med.id,
      );

      final stored = await storedMedicine(med.id);
      expect(stored.sellingPriceIsOverride, isFalse);
      expect(stored.sellingPrice, 520);

      final audits = await auditsOf('medicine.price_auto_resumed');
      expect(audits, hasLength(1));
      final payload =
          jsonDecode(audits.single.newValues!) as Map<String, Object?>;
      expect(payload['previousPrice'], 1234);
      expect(payload['newPrice'], 520);
    });

    test('a Pharmacist override attempt is rejected with zero writes',
        () async {
      final med = await seedMedicine(price: 520);
      await expectLater(
        pricing.overridePrice(
          actorId: pharmacistId,
          medicineId: med.id,
          newPriceStorage: 1234,
          reason: 'Nope',
        ),
        throwsA(isA<AuthorizationException>()),
      );
      final stored = await storedMedicine(med.id);
      expect(stored.sellingPrice, 520);
      expect(stored.sellingPriceIsOverride, isFalse);
      expect(await auditsOf('medicine.price_overridden'), isEmpty);
    });

    test('an empty reason and a non-positive price are rejected '
        'before any write', () async {
      final med = await seedMedicine(price: 520);
      await expectLater(
        pricing.overridePrice(
          actorId: adminId,
          medicineId: med.id,
          newPriceStorage: 1234,
          reason: '   ',
        ),
        throwsA(isA<BusinessLogicException>()),
      );
      await expectLater(
        pricing.overridePrice(
          actorId: adminId,
          medicineId: med.id,
          newPriceStorage: 0,
          reason: 'Free',
        ),
        throwsA(isA<ValidationException>()),
      );
      final stored = await storedMedicine(med.id);
      expect(stored.sellingPrice, 520);
      expect(stored.sellingPriceIsOverride, isFalse);
      expect(await auditsOf('medicine.price_overridden'), isEmpty);
    });

    test('the audit formatter shows the price transition but NEVER '
        'the override reason', () async {
      const sentinel = 'SENTINEL-REASON-9f3c';
      final med = await seedMedicine(price: 520);
      await pricing.overridePrice(
        actorId: adminId,
        medicineId: med.id,
        newPriceStorage: 1234,
        reason: sentinel,
      );

      final rows = await auditDao.getAll(pharmacyId, limit: 100);
      final row = rows.firstWhere(
        (r) => r.log.action == 'medicine.price_overridden',
      );
      final view = AuditPayloadFormatter.toView(row);
      expect(view.actionLabelKey, 'auditAction.medicine.price_overridden');
      final priceField = view.summary.firstWhere(
        (f) => f.labelKey == 'auditFieldPrice',
      );
      expect(priceField.value, contains('→'));
      expect(priceField.value, contains('12.34'));
      for (final field in view.summary) {
        expect(field.value, isNot(contains(sentinel)));
      }
    });
  });

  // ---------------------------------------------------------------------
  // Historical sales
  // ---------------------------------------------------------------------

  test('historical sale unit prices never change when costs and '
      'markup move afterwards', () async {
    final med = await seedMedicine(price: 1000);
    await addBatch(med.id, purchasePrice: 400, quantityStorage: 1000000);

    final sale = await saleService.createSale(
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      items: [
        SaleCartItemInput(
          medicineId: med.id,
          medicineName: 'Medicine',
          quantity: 10,
          unitPrice: 10.0,
        ),
      ],
      payment: const SalePaymentInput(
        method: PaymentMethod.cash,
        amount: 100.0,
      ),
    );
    final itemBefore = (await db.select(db.saleItems).get()).single;
    expect(itemBefore.unitPrice, 1000);
    expect(itemBefore.saleId, sale.sale.id);

    // Move everything: markup 30% -> 90%, plus a costly receipt.
    await settingsService.updatePharmacy(
      adminId,
      const PharmacySettingsInput(
        name: 'Pricing Pharmacy',
        markupPercentX100: 9000,
      ),
    );
    await receive(med.id, 100, 20.0, batchNumber: 'RCV-D');
    // The live price DID move (sanity: the medicine repriced).
    expect(await storedPrice(med.id), isNot(1000));

    final itemAfter = (await db.select(db.saleItems).get()).single;
    expect(itemAfter.unitPrice, 1000);
    expect(itemAfter.total, itemBefore.total);
  });

  // ---------------------------------------------------------------------
  // Convergence under adversarial ordering
  // ---------------------------------------------------------------------

  group('convergence', () {
    test('sale-then-receipt ends at the formula over final stock',
        () async {
      final med = await seedMedicine(price: 0);
      await addBatch(
        med.id,
        purchasePrice: 400,
        quantityStorage: 1000000,
        expiry: '2027-06-30',
      );

      await sell(med.id, 400, 5.20);
      expect(await storedPrice(med.id), 520);
      await receive(med.id, 600, 7.0, batchNumber: 'RCV-E');

      // Final stock: 600u @ 400 + 600u @ 700 -> WAC 550 -> 715.
      expect(await storedPrice(med.id), 715);
    });

    test('receipt-then-sale ends at the same formula over final '
        'stock', () async {
      final med = await seedMedicine(price: 0);
      await addBatch(
        med.id,
        purchasePrice: 400,
        quantityStorage: 1000000,
        expiry: '2027-06-30', // FEFO: the sale consumes this batch
      );

      await receive(med.id, 600, 7.0, batchNumber: 'RCV-F');
      await sell(med.id, 400, 5.20);

      // Final stock: 600u @ 400 + 600u @ 700 -> WAC 550 -> 715.
      expect(await storedPrice(med.id), 715);
    });
  });

  // ---------------------------------------------------------------------
  // Bulk Entry pricing
  // ---------------------------------------------------------------------

  group('bulk entry pricing', () {
    BulkMedicineRow medRow(String name) => BulkMedicineRow(
      name: name,
      dosageForm: 'Tablet',
      baseUnit: 'tablet',
      category: ExistingCategoryRef(categoryId),
    );

    /// [total] is the TOTAL batch cost (C-4.11 input semantics).
    /// The call sites pass totals equal to the old unit cost x
    /// quantity (400.00 = 4.00 x 100; 1800.00 = 6.00 x 300), so the
    /// computed unit costs — and every assertion below — are
    /// unchanged.
    BulkBatchRow batchRow(
      BulkMedicineRef ref,
      String number,
      String qty,
      String total,
    ) => BulkBatchRow(
      medicine: ref,
      batchNumber: number,
      quantity: qty,
      totalPurchaseCost: total,
      expiryDate: '2028-06-30',
    );

    test('a session medicine with two batches commits at the '
        'calculated price; the preview shows the same working',
        () async {
      final plan = await bulkEntryService.validate(
        adminId,
        categories: const [],
        medicines: [medRow('BulkMed')],
        batches: [
          batchRow(const SessionMedicineRef(0), 'BK-1', '100', '400.00'),
          batchRow(const SessionMedicineRef(0), 'BK-2', '300', '1800.00'),
        ],
      );

      final preview = plan.pricePreviews.single;
      expect(preview.sessionMedicineRow, 0);
      expect(preview.isOverride, isFalse);
      expect(preview.computation, isNotNull);
      expect(preview.computation!.totalQuantityStorage, 400000);
      expect(preview.computation!.weightedAverageCostStorage, 550);
      expect(preview.computation!.markupPercentX100, 3000);
      expect(preview.computation!.sellingPriceStorage, 715);

      await bulkEntryService.commit(adminId, plan);
      final created = (await db.select(db.medicines).get()).single;
      // (400x100 + 600x300) / 400 = 550 -> x1.3 = 715.
      expect(created.sellingPrice, 715);
      expect(created.sellingPriceIsOverride, isFalse);
    });

    test('a session medicine without batches commits at 0 and its '
        'preview is the awaiting state', () async {
      final plan = await bulkEntryService.validate(
        adminId,
        categories: const [],
        medicines: [medRow('NoStockMed')],
        batches: const [],
      );

      final preview = plan.pricePreviews.single;
      expect(preview.computation, isNull);
      expect(preview.isAwaiting, isTrue);

      await bulkEntryService.commit(adminId, plan);
      final created = (await db.select(db.medicines).get()).single;
      expect(created.sellingPrice, 0);
      expect(created.sellingPriceIsOverride, isFalse);
    });

    test('an existing override medicine receiving a bulk batch '
        'keeps its manual price', () async {
      final med = await seedMedicine(price: 9999, override: true);
      final plan = await bulkEntryService.validate(
        adminId,
        categories: const [],
        medicines: const [],
        batches: [
          batchRow(ExistingMedicineRef(med.id), 'BK-9', '50', '200.00'),
        ],
      );

      final preview = plan.pricePreviews.single;
      expect(preview.existingMedicineId, med.id);
      expect(preview.isOverride, isTrue);
      expect(preview.computation, isNull);

      await bulkEntryService.commit(adminId, plan);
      expect(await storedPrice(med.id), 9999);
      expect(await batchCountFor(db, med.id), 1);
    });

    test('the preview for an existing medicine combines existing '
        'and session batches; commit lands on the same price',
        () async {
      final med = await seedMedicine(price: 0);
      await addBatch(med.id, purchasePrice: 400, quantityStorage: 100000);

      final plan = await bulkEntryService.validate(
        adminId,
        categories: const [],
        medicines: const [],
        batches: [
          batchRow(ExistingMedicineRef(med.id), 'BK-10', '100', '600.00'),
        ],
      );

      final preview = plan.pricePreviews.single;
      expect(preview.computation!.totalQuantityStorage, 200000);
      expect(preview.computation!.weightedAverageCostStorage, 500);
      expect(preview.computation!.sellingPriceStorage, 650);

      await bulkEntryService.commit(adminId, plan);
      expect(await storedPrice(med.id), 650);
    });
  });
}

Future<int> batchCountFor(AppDatabase db, String medicineId) async =>
    (await (db.select(db.batches)
          ..where((t) => t.medicineId.equals(medicineId)))
        .get())
        .length;
