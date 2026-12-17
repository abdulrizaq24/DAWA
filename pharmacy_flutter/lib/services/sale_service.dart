import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:intl/intl.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/scaled_values.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/daos/batch_dao.dart';
import '../data/daos/inventory_dao.dart';
import '../data/daos/sale_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';
import 'authorization_service.dart';
import 'pricing_service.dart';
import 'sales_pin_service.dart';

class SaleCartItemInput {
  final String medicineId;
  final String medicineName;
  final double quantity;
  final double unitPrice;
  final double discount;

  const SaleCartItemInput({
    required this.medicineId,
    required this.medicineName,
    required this.quantity,
    required this.unitPrice,
    this.discount = 0.0,
  });

  double get total => (quantity * unitPrice) - discount;
}

class SalePaymentInput {
  final PaymentMethod method;
  final double amount;
  final String? transactionReference;

  const SalePaymentInput({
    required this.method,
    required this.amount,
    this.transactionReference,
  });
}

abstract class ISaleService {
  /// Ordinary POS checkout. Prescription-only and controlled medicines
  /// are REJECTED here with a [RestrictedMedicineException]; they may
  /// only be dispensed against a valid prescription (see
  /// [createSaleInTransaction]).
  ///
  /// Feature D: the sale is authorized by a per-user 4-digit sales
  /// PIN ([salesPin]). The PIN identifies the authorizing user; the
  /// sale's `soldById` is DERIVED from the verified PIN owner, never
  /// supplied by the caller, so a sale can never be attributed to
  /// anyone other than the person who entered the PIN.
  Future<SaleWithDetails> createSale({
    required String pharmacyId,
    required String salesPin,
    String? patientId,
    required List<SaleCartItemInput> items,
    required SalePaymentInput payment,
    double taxRate,
  });

  /// Executes the same sale as [createSale] but WITHOUT opening a
  /// transaction; the caller MUST already be inside a database transaction
  /// (e.g. `_db.transaction`). All writes join the caller's transaction.
  ///
  /// This is the PRESCRIPTION-AUTHORIZED dispensing path and the only
  /// entry point through which prescription-only or controlled medicines
  /// may be sold. Its sole caller is
  /// `PrescriptionService.dispensePrescription`, which authorizes the
  /// cart against a stored prescription — status, items, and remaining
  /// quantities — inside the caller's atomic transaction. Direct POS
  /// callers must use [createSale], which enforces the restriction.
  Future<SaleWithDetails> createSaleInTransaction({
    required String pharmacyId,
    required String soldById,
    String? patientId,
    required List<SaleCartItemInput> items,
    required SalePaymentInput payment,
    double taxRate,
  });
}

class SaleService implements ISaleService {
  final AppDatabase _db;
  final ISaleDao _saleDao;
  final IBatchDao _batchDao;
  final IInventoryDao _inventoryDao;

  const SaleService(
    this._db,
    this._saleDao,
    this._batchDao,
    this._inventoryDao,
  );

  /// Service-layer authorization guard, built from the same database so
  /// the constructor contract stays unchanged.
  AuthorizationService get _authz => AuthorizationService(AuthDao(_db));

  /// Automatic Selling Price recalculation, built the same way. Its
  /// `recalculateInTransaction` joins whatever transaction the sale
  /// writes are running in.
  PricingService get _pricing =>
      PricingService(_db, AuthDao(_db), AuditDao(_db));

  /// Sales-PIN verification (Feature D), built the same way. Its
  /// verification transaction commits before the sale transaction
  /// opens, so the two never nest.
  SalesPinService get _salesPin =>
      SalesPinService(_db, AuthDao(_db), AuditDao(_db));

  String _generateInvoiceNumber() {
    final now = DateTime.now();
    final dateStr = DateFormat('yyyyMMdd').format(now);
    final randomPart = UuidGenerator.v4().substring(0, 6).toUpperCase();
    return 'INV-$dateStr-$randomPart';
  }

  @override
  Future<SaleWithDetails> createSale({
    required String pharmacyId,
    required String salesPin,
    String? patientId,
    required List<SaleCartItemInput> items,
    required SalePaymentInput payment,
    double taxRate = 0.0,
  }) async {
    // Feature D: verify the sales PIN FIRST. It identifies the
    // authorizing user; every check and write below attributes the
    // sale to that user. A failed verification (wrong PIN, no PIN,
    // inactive user, pharmacy locked) throws before any sale state
    // exists — no stock moves and no partial record is written.
    final authorizer = await _salesPin.verifySalesPin(
      pharmacyId: pharmacyId,
      pin: salesPin,
    );
    final soldById = authorizer.id;
    await _authz.requirePermission(soldById, Permission.posSale);
    // POS restriction: prescription-only and controlled medicines must
    // never leave through ordinary checkout. This runs before any sale
    // write, so a rejected cart leaves zero partial state.
    final restricted = await _restrictedMedicinesIn(items);
    if (restricted.isNotEmpty) {
      await _auditRestrictedAttempt(
        pharmacyId: pharmacyId,
        actorId: soldById,
        restricted: restricted,
      );
      throw RestrictedMedicineException([
        for (final medicine in restricted) medicine.name,
      ]);
    }
    final prepared = _prepareSale(
      items: items,
      payment: payment,
      taxRate: taxRate,
    );
    return _db.transaction(
      () => _executeSaleWrites(
        pharmacyId: pharmacyId,
        soldById: soldById,
        patientId: patientId,
        payment: payment,
        prepared: prepared,
      ),
    );
  }

  /// Returns the medicines referenced by [items] whose classification is
  /// prescription-only or controlled (anything other than OTC).
  Future<List<Medicine>> _restrictedMedicinesIn(
    List<SaleCartItemInput> items,
  ) async {
    final ids = {for (final item in items) item.medicineId};
    if (ids.isEmpty) return const [];
    final rows = await (_db.select(
      _db.medicines,
    )..where((t) => t.id.isIn(ids.toList()))).get();
    return [
      for (final medicine in rows)
        if (medicine.prescriptionStatus != ControlledStatus.otc) medicine,
    ];
  }

  /// Records a blocked POS attempt for a restricted medicine. Audit
  /// failures are swallowed deliberately: the rejection must be thrown
  /// regardless, and an audit problem must never turn a blocked sale
  /// into a successful one.
  Future<void> _auditRestrictedAttempt({
    required String pharmacyId,
    required String actorId,
    required List<Medicine> restricted,
  }) async {
    try {
      await AuditDao(_db).insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(pharmacyId),
          actorId: Value(actorId),
          action: const Value('sale.restricted_medicine_blocked'),
          entityType: const Value('medicine'),
          newValues: Value(
            jsonEncode([
              for (final medicine in restricted)
                {
                  'id': medicine.id,
                  'name': medicine.name,
                  'status': medicine.prescriptionStatus.name,
                },
            ]),
          ),
          createdAt: Value(nowMs()),
        ),
      );
    } on Object {
      // Intentionally ignored — see doc comment above.
    }
  }

  @override
  Future<SaleWithDetails> createSaleInTransaction({
    required String pharmacyId,
    required String soldById,
    String? patientId,
    required List<SaleCartItemInput> items,
    required SalePaymentInput payment,
    double taxRate = 0.0,
  }) async {
    // Read-only re-validation: when called from dispensing, this joins the
    // caller's transaction without altering its structure.
    await _authz.requirePermission(soldById, Permission.posSale);
    final prepared = _prepareSale(
      items: items,
      payment: payment,
      taxRate: taxRate,
    );
    return _executeSaleWrites(
      pharmacyId: pharmacyId,
      soldById: soldById,
      patientId: patientId,
      payment: payment,
      prepared: prepared,
    );
  }

  /// Pure preparation for a sale: validates the cart, merges duplicate
  /// medicines into one line, computes totals, checks the payment covers
  /// the bill, and generates the invoice number and sale id. Performs NO
  /// database access; safe to run inside or outside a transaction.
  _PreparedSale _prepareSale({
    required List<SaleCartItemInput> items,
    required SalePaymentInput payment,
    required double taxRate,
  }) {
    if (items.isEmpty) {
      throw const ValidationException('The sales cart cannot be empty.');
    }
    if (taxRate < 0 || taxRate > 1) {
      throw const ValidationException('Tax rate must be between 0 and 1.');
    }

    // Validate every line and merge duplicate medicines into one line.
    // Without merging, FEFO allocations are keyed by medicineId and a
    // duplicated medicine overwrites its own allocation while its batches
    // get deducted twice (review 02, M1).
    final mergedByMedicine = <String, SaleCartItemInput>{};
    for (final item in items) {
      if (item.quantity <= 0) {
        throw ValidationException(
          'Quantity ${item.medicineName} must be greater than 0.',
        );
      }
      if (item.unitPrice < 0) {
        throw ValidationException(
          'Unit price for ${item.medicineName} cannot be negative.',
        );
      }
      final lineGross = item.quantity * item.unitPrice;
      if (item.discount < 0 || item.discount > lineGross) {
        throw ValidationException(
          'Discount for ${item.medicineName} must be between 0 and $lineGross.',
        );
      }
      final existing = mergedByMedicine[item.medicineId];
      if (existing == null) {
        mergedByMedicine[item.medicineId] = item;
      } else {
        if (existing.unitPrice != item.unitPrice) {
          throw ValidationException(
            '${item.medicineName} appears more than once with different '
            'unit prices; split it into separate sales.',
          );
        }
        mergedByMedicine[item.medicineId] = SaleCartItemInput(
          medicineId: item.medicineId,
          medicineName: item.medicineName,
          quantity: existing.quantity + item.quantity,
          unitPrice: item.unitPrice,
          discount: existing.discount + item.discount,
        );
      }
    }
    items = mergedByMedicine.values.toList(growable: false);

    double subtotal = 0.0;
    double totalDiscount = 0.0;
    for (final item in items) {
      subtotal += item.quantity * item.unitPrice;
      totalDiscount += item.discount;
    }

    final totalTax = (subtotal - totalDiscount) * taxRate;
    final grandTotal = (subtotal - totalDiscount) + totalTax;

    if (grandTotal < 0) {
      throw const ValidationException('Sale total cannot be negative.');
    }
    if (payment.amount < grandTotal) {
      throw ValidationException('Paid amount is less than the total bill.');
    }

    final invoiceNumber = _generateInvoiceNumber();
    final saleId = UuidGenerator.v4();

    return _PreparedSale(
      items: items,
      subtotal: subtotal,
      totalDiscount: totalDiscount,
      totalTax: totalTax,
      grandTotal: grandTotal,
      invoiceNumber: invoiceNumber,
      saleId: saleId,
    );
  }

  /// Performs every database write of a sale, in the original order:
  /// FEFO batch read + stock validation, sale header, sale items with
  /// batch allocations and inventory audit rows, payment, and the final
  /// read-back. Runs on whatever transaction (if any) the caller provides:
  /// [createSale] wraps it in `_db.transaction`, while
  /// [createSaleInTransaction] calls it directly so the writes join the
  /// caller's transaction.
  Future<SaleWithDetails> _executeSaleWrites({
    required String pharmacyId,
    required String soldById,
    required String? patientId,
    required SalePaymentInput payment,
    required _PreparedSale prepared,
  }) async {
    final items = prepared.items;
    final subtotal = prepared.subtotal;
    final totalDiscount = prepared.totalDiscount;
    final totalTax = prepared.totalTax;
    final grandTotal = prepared.grandTotal;
    final invoiceNumber = prepared.invoiceNumber;
    final saleId = prepared.saleId;
    // 1. Eksekusi FEFO dan validasi stok per item
    final preparedItemBatches = <String, List<_AllocatedBatch>>{};

    for (final item in items) {
      final availableBatches = await _batchDao.getAvailableBatchesFEFO(
        pharmacyId,
        item.medicineId,
      );

      final totalAvailable = availableBatches.fold<double>(
        0.0,
        (sum, b) =>
            sum + ScaledValueConverter.storageToQuantity(b.currentQuantity),
      );

      if (totalAvailable < item.quantity) {
        throw InsufficientStockException(
          'Insufficient stock for "${item.medicineName}". '
          'Available: $totalAvailable, requested: ${item.quantity}',
        );
      }

      // FEFO allocation logic
      double remainingToAllocate = item.quantity;
      final allocations = <_AllocatedBatch>[];

      for (final batch in availableBatches) {
        if (remainingToAllocate <= 0) break;

        final batchQuantity = ScaledValueConverter.storageToQuantity(
          batch.currentQuantity,
        );
        final qtyFromThisBatch = batchQuantity >= remainingToAllocate
            ? remainingToAllocate
            : batchQuantity;

        allocations.add(
          _AllocatedBatch(batch: batch, quantity: qtyFromThisBatch),
        );

        remainingToAllocate -= qtyFromThisBatch;
      }

      preparedItemBatches[item.medicineId] = allocations;
    }

    // 2. Insert Sale header
    await _saleDao.insertSale(
      SalesCompanion(
        id: Value(saleId),
        pharmacyId: Value(pharmacyId),
        patientId: Value(patientId),
        soldById: Value(soldById),
        invoiceNumber: Value(invoiceNumber),
        subtotal: Value(ScaledValueConverter.moneyToStorage(subtotal)),
        discount: Value(ScaledValueConverter.moneyToStorage(totalDiscount)),
        tax: Value(ScaledValueConverter.moneyToStorage(totalTax)),
        total: Value(ScaledValueConverter.moneyToStorage(grandTotal)),
        status: const Value(SaleStatus.completed),
        saleDate: Value(nowMs()),
        createdAt: Value(nowMs()),
        updatedAt: Value(nowMs()),
      ),
    );

    // 3. Insert SaleItems and update Batches
    for (final item in items) {
      final saleItemId = UuidGenerator.v4();
      await _saleDao.insertSaleItem(
        SaleItemsCompanion(
          id: Value(saleItemId),
          saleId: Value(saleId),
          medicineId: Value(item.medicineId),
          quantity: Value(
            ScaledValueConverter.quantityToStorage(item.quantity),
          ),
          unitPrice: Value(ScaledValueConverter.moneyToStorage(item.unitPrice)),
          discount: Value(ScaledValueConverter.moneyToStorage(item.discount)),
          total: Value(ScaledValueConverter.moneyToStorage(item.total)),
          createdAt: Value(nowMs()),
        ),
      );

      final allocations = preparedItemBatches[item.medicineId]!;
      for (final alloc in allocations) {
        // Record sale_item_batches
        await _db
            .into(_db.saleItemBatches)
            .insert(
              SaleItemBatchesCompanion(
                id: Value(UuidGenerator.v4()),
                saleItemId: Value(saleItemId),
                batchId: Value(alloc.batch.id),
                quantity: Value(
                  ScaledValueConverter.quantityToStorage(alloc.quantity),
                ),
                createdAt: Value(nowMs()),
              ),
            );

        // Update batch currentQuantity (domain units; the DAO converts)
        final newQty =
            ScaledValueConverter.storageToQuantity(
              alloc.batch.currentQuantity,
            ) -
            alloc.quantity;
        await _batchDao.updateQuantity(alloc.batch.id, newQty);

        // Record inventory audit transaction (SALE mutasi keluar)
        await _inventoryDao.recordTransaction(
          InventoryTransactionsCompanion(
            id: Value(UuidGenerator.v4()),
            pharmacyId: Value(pharmacyId),
            medicineId: Value(item.medicineId),
            batchId: Value(alloc.batch.id),
            transactionType: const Value(InventoryTransactionType.sale),
            quantity: Value(
              ScaledValueConverter.quantityToStorage(-alloc.quantity),
            ),
            referenceType: const Value(ReferenceType.sale),
            referenceId: Value(saleId),
            reason: Value('POS Sale $invoiceNumber'),
            createdById: Value(soldById),
            createdAt: Value(nowMs()),
          ),
        );
      }
    }

    // 4. Insert Payment record
    await _saleDao.insertPayment(
      PaymentsCompanion(
        id: Value(UuidGenerator.v4()),
        saleId: Value(saleId),
        paymentMethod: Value(payment.method),
        amount: Value(ScaledValueConverter.moneyToStorage(payment.amount)),
        status: const Value(PaymentStatus.completed),
        transactionReference: Value(payment.transactionReference),
        paidAt: Value(nowMs()),
        createdAt: Value(nowMs()),
      ),
    );

    // 5. Automatic Selling Price: the deductions above changed the
    // remaining stock, so each distinct sold medicine is repriced
    // from what remains — inside this same transaction, for POS
    // sales and prescription dispensing alike (both flow through
    // here). Override-flagged medicines are skipped by the service.
    for (final medicineId in {for (final item in items) item.medicineId}) {
      await _pricing.recalculateInTransaction(
        pharmacyId: pharmacyId,
        medicineId: medicineId,
      );
    }

    final result = await _saleDao.getById(saleId);
    return result!;
  }
}

/// Output of [SaleService._prepareSale]: the validated, merged cart plus
/// every computed total and generated id a sale needs, ready for
/// [SaleService._executeSaleWrites].
class _PreparedSale {
  final List<SaleCartItemInput> items;
  final double subtotal;
  final double totalDiscount;
  final double totalTax;
  final double grandTotal;
  final String invoiceNumber;
  final String saleId;

  const _PreparedSale({
    required this.items,
    required this.subtotal,
    required this.totalDiscount,
    required this.totalTax,
    required this.grandTotal,
    required this.invoiceNumber,
    required this.saleId,
  });
}

class _AllocatedBatch {
  final Batche batch;
  final double quantity;

  const _AllocatedBatch({required this.batch, required this.quantity});
}
