import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/constants/app_constants.dart';
import '../core/errors/exceptions.dart';
import '../core/utils/scaled_values.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/daos/batch_dao.dart';
import '../data/daos/inventory_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';
import 'authorization_service.dart';
import 'pricing_service.dart';

abstract class IInventoryService {
  Future<void> createBatch({
    required String pharmacyId,
    required String medicineId,
    required String batchNumber,
    required String expiryDate,
    required double quantity,
    required double purchasePrice,
    required String userId,
  });

  Future<void> adjustStock({
    required String pharmacyId,
    required String medicineId,
    required String batchId,
    required double newPhysicalQuantity,
    required InventoryTransactionType type,
    required String reason,
    required String userId,
  });

  Future<void> correctBatchExpiryDate({
    required String pharmacyId,
    required String batchId,
    required String newExpiryDate,
    required String reason,
    required String userId,
  });

  Future<List<LowStockMedicine>> getLowStockMedicines(String pharmacyId);
  Future<List<Batche>> getExpiringBatches(
    String pharmacyId, {
    int daysThreshold,
  });
  Future<List<Batche>> getExpiredBatches(String pharmacyId);
}

class InventoryService implements IInventoryService {
  final AppDatabase _db;
  final IBatchDao _batchDao;
  final IInventoryDao _inventoryDao;

  const InventoryService(this._db, this._batchDao, this._inventoryDao);

  /// Service-layer authorization guard, built from the same database so
  /// the constructor contract stays unchanged.
  AuthorizationService get _authz => AuthorizationService(AuthDao(_db));

  /// Audit writer over the same database handle, so its inserts join
  /// the ambient service transaction (the PrescriptionService pattern).
  IAuditDao get _auditDao => AuditDao(_db);

  /// Automatic Selling Price recalculation, built the same way; its
  /// `recalculateInTransaction` joins the adjustment transaction.
  PricingService get _pricing =>
      PricingService(_db, AuthDao(_db), AuditDao(_db));

  /// Creates a stock batch for a medicine (C-11: the first-batch
  /// flow behind Add Stock on the Medicines screen).
  ///
  /// This is the standalone counterpart of the batch creation that
  /// already exists inside PurchaseService.receiveGoods (which is
  /// bound to a purchase order and its receipt records) and inside
  /// BulkEntryService's commit (which is bound to a bulk plan): the
  /// batch row, the inventory-ledger row and the repricing all
  /// follow those implementations exactly — one transaction, the
  /// batch's received and current quantities both start at the
  /// entered quantity, the ledger records an adjustment-type entry
  /// with reference type `other` (the Bulk Entry precedent for
  /// opening stock that arrives outside a purchase receipt), and
  /// the medicine is repriced from its full remaining stock inside
  /// the same transaction.
  ///
  /// Authorization mirrors the rest of the Medicines stock actions
  /// ([Permission.adjustStock]). Validation mirrors the existing
  /// rules: the batch number is required, the expiry date must be a
  /// strict canonical `yyyy-MM-dd` date (the same check as
  /// [correctBatchExpiryDate]), the quantity must be positive, the
  /// purchase price cannot be negative, and a batch number that
  /// already exists for the medicine is rejected (batch identity is
  /// pharmacy + medicine + batch number, as in receiveGoods).
  /// Batches carry no supplier in this schema — suppliers belong to
  /// purchase orders — so none is recorded here.
  @override
  Future<void> createBatch({
    required String pharmacyId,
    required String medicineId,
    required String batchNumber,
    required String expiryDate,
    required double quantity,
    required double purchasePrice,
    required String userId,
  }) async {
    await _authz.requirePermission(userId, Permission.adjustStock);
    final trimmedBatchNumber = batchNumber.trim();
    if (trimmedBatchNumber.isEmpty) {
      throw const ValidationException('Batch number is required.');
    }
    if (!_isStrictExpiryDate(expiryDate)) {
      throw const ValidationException(
        'Expiry date must be a valid date in yyyy-MM-dd format.',
      );
    }
    if (quantity <= 0) {
      throw const ValidationException('Quantity must be greater than zero.');
    }
    if (purchasePrice < 0) {
      throw const ValidationException('Purchase price cannot be negative.');
    }

    await _db.transaction(() async {
      final medicine =
          await (_db.select(_db.medicines)..where(
                (t) =>
                    t.id.equals(medicineId) & t.pharmacyId.equals(pharmacyId),
              ))
              .getSingleOrNull();
      if (medicine == null) {
        throw const NotFoundException('Medicine not found.');
      }

      final existing =
          await (_db.select(_db.batches)..where(
                (t) =>
                    t.pharmacyId.equals(pharmacyId) &
                    t.medicineId.equals(medicineId) &
                    t.batchNumber.equals(trimmedBatchNumber),
              ))
              .getSingleOrNull();
      if (existing != null) {
        throw ValidationException(
          'A batch with number $trimmedBatchNumber already exists for '
          'this medicine.',
        );
      }

      final batchId = UuidGenerator.v4();
      final ts = nowMs();
      await _batchDao.insert(
        BatchesCompanion(
          id: Value(batchId),
          pharmacyId: Value(pharmacyId),
          medicineId: Value(medicineId),
          batchNumber: Value(trimmedBatchNumber),
          expiryDate: Value(expiryDate),
          purchasePrice: Value(
            ScaledValueConverter.moneyToStorage(purchasePrice),
          ),
          receivedQuantity: Value(
            ScaledValueConverter.quantityToStorage(quantity),
          ),
          currentQuantity: Value(
            ScaledValueConverter.quantityToStorage(quantity),
          ),
          receivedAt: Value(ts),
          createdAt: Value(ts),
          updatedAt: Value(ts),
        ),
      );

      await _inventoryDao.recordTransaction(
        InventoryTransactionsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(pharmacyId),
          medicineId: Value(medicineId),
          batchId: Value(batchId),
          transactionType: const Value(InventoryTransactionType.adjustment),
          quantity: Value(ScaledValueConverter.quantityToStorage(quantity)),
          referenceType: const Value(ReferenceType.other),
          reason: const Value('Initial stock (first batch)'),
          createdById: Value(userId),
          createdAt: Value(ts),
        ),
      );

      // Automatic Selling Price: the new batch changed this
      // medicine's remaining stock, so it is repriced from its full
      // remaining stock — inside this same transaction (the
      // adjustStock / receiveGoods pattern). Override-flagged
      // medicines are skipped by the service.
      await _pricing.recalculateInTransaction(
        pharmacyId: pharmacyId,
        medicineId: medicineId,
      );
    });
  }

  @override
  Future<void> adjustStock({
    required String pharmacyId,
    required String medicineId,
    required String batchId,
    required double newPhysicalQuantity,
    required InventoryTransactionType type,
    required String reason,
    required String userId,
  }) async {
    await _authz.requirePermission(userId, Permission.adjustStock);
    if (newPhysicalQuantity < 0) {
      throw const ValidationException('Physical quantity cannot be negative.');
    }
    if (reason.trim().isEmpty) {
      throw const ValidationException(
        'A reason is required for a stock adjustment.',
      );
    }
    // Manual adjustments may only be recorded as adjustment-like types;
    // purchase/sale/return types are written by their own services, or the
    // inventory ledger classification becomes meaningless (review 02, M10).
    const allowedTypes = {
      InventoryTransactionType.adjustment,
      InventoryTransactionType.damage,
      InventoryTransactionType.expiry,
    };
    if (!allowedTypes.contains(type)) {
      throw ValidationException(
        'Stock adjustments cannot use transaction type ${type.name}.',
      );
    }

    await _db.transaction(() async {
      // Read the batch inside the transaction and verify it really belongs
      // to the pharmacy/medicine the caller claims (review 02, M10).
      final batch = await _batchDao.getById(batchId);
      if (batch == null) {
        throw const NotFoundException('Medicine batch not found.');
      }
      if (batch.pharmacyId != pharmacyId || batch.medicineId != medicineId) {
        throw const ValidationException(
          'Batch does not belong to the given pharmacy/medicine.',
        );
      }

      final delta =
          newPhysicalQuantity -
          ScaledValueConverter.storageToQuantity(batch.currentQuantity);
      if (delta == 0) return; // Tidak ada perubahan kuantitas

      await _batchDao.updateQuantity(batchId, newPhysicalQuantity);

      await _inventoryDao.recordTransaction(
        InventoryTransactionsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(pharmacyId),
          medicineId: Value(medicineId),
          batchId: Value(batchId),
          transactionType: Value(type),
          quantity: Value(ScaledValueConverter.quantityToStorage(delta)),
          referenceType: const Value(ReferenceType.adjustment),
          reason: Value(reason.trim()),
          createdById: Value(userId),
          createdAt: Value(nowMs()),
        ),
      );

      // Automatic Selling Price: the adjustment changed this batch's
      // remaining quantity, so the medicine is repriced from its
      // full remaining stock — inside this same transaction. (The
      // delta == 0 early return above correctly skips this: nothing
      // changed.) Override-flagged medicines are skipped by the
      // service.
      await _pricing.recalculateInTransaction(
        pharmacyId: pharmacyId,
        medicineId: medicineId,
      );
    });
  }

  /// Corrects the stored expiry date of an existing batch (Feature B).
  ///
  /// Admin-only ([Permission.correctBatchExpiry]): the stored string
  /// is the basis of FEFO allocation and of every expiry
  /// classification, so rewriting it is an administrator action. A
  /// non-empty correction [reason] is mandatory and is stored in the
  /// audit payload (it is never displayed by the audit viewer — the
  /// cancellation precedent). [newExpiryDate] must be a canonical
  /// `yyyy-MM-dd` string; correcting to an earlier date — even one
  /// that makes the batch expired — is a legitimate correction and is
  /// NOT restricted, and correcting an expired batch forward is
  /// equally allowed. A same-date "correction" is rejected as a
  /// validation error: a no-op edit writes no audit row.
  ///
  /// The batch re-read, the expiry update, and the audit insert run
  /// inside ONE transaction. Only the expiryDate column changes (see
  /// [IBatchDao.updateExpiryDate]); quantity, purchase price,
  /// medicine, pharmacy, and all sales/purchase history are untouched.
  /// There is deliberately NO try/catch around the audit insert: if
  /// it fails, the whole correction rolls back, so a stored expiry
  /// date can never change without its audit trail (the Phase F
  /// contract).
  @override
  Future<void> correctBatchExpiryDate({
    required String pharmacyId,
    required String batchId,
    required String newExpiryDate,
    required String reason,
    required String userId,
  }) async {
    await _authz.requirePermission(userId, Permission.correctBatchExpiry);
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw const BusinessLogicException('A correction reason is required.');
    }
    if (!_isStrictExpiryDate(newExpiryDate)) {
      throw const ValidationException(
        'Expiry date must be a valid date in yyyy-MM-dd format.',
      );
    }

    await _db.transaction(() async {
      // Re-read inside the transaction. A batch of another pharmacy
      // is indistinguishable from a missing one (the MasterDataService
      // cross-pharmacy convention): both are NotFound.
      final batch = await _batchDao.getById(batchId);
      if (batch == null || batch.pharmacyId != pharmacyId) {
        throw const NotFoundException('Medicine batch not found.');
      }
      if (batch.expiryDate == newExpiryDate) {
        throw const ValidationException(
          'The new expiry date is the same as the current expiry date.',
        );
      }

      await _batchDao.updateExpiryDate(batchId, newExpiryDate);

      await _auditDao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(batch.pharmacyId),
          actorId: Value(userId),
          action: const Value('batch.expiry_corrected'),
          entityType: const Value('batch'),
          entityId: Value(batchId),
          newValues: Value(
            jsonEncode({
              'medicineId': batch.medicineId,
              'previousExpiryDate': batch.expiryDate,
              'newExpiryDate': newExpiryDate,
              'reason': trimmedReason,
            }),
          ),
          createdAt: Value(nowMs()),
        ),
      );
    });
  }

  /// Strict canonical-date check (design §4.1): the string must be
  /// exactly `yyyy-MM-dd` AND survive a round trip through
  /// [DateTime.parse] — `DateTime.parse` alone normalizes impossible
  /// dates (e.g. `2026-02-31` becomes a March date), so the
  /// round-trip comparison is what makes the validation strict.
  static final RegExp _expiryDatePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  static bool _isStrictExpiryDate(String value) {
    if (!_expiryDatePattern.hasMatch(value)) return false;
    try {
      return dateToExpiryString(DateTime.parse(value)) == value;
    } on Object {
      return false;
    }
  }

  @override
  Future<List<LowStockMedicine>> getLowStockMedicines(String pharmacyId) async {
    return _inventoryDao.getLowStockMedicines(pharmacyId);
  }

  @override
  Future<List<Batche>> getExpiringBatches(
    String pharmacyId, {
    int daysThreshold = expiringSoonThresholdDays,
  }) async {
    return _batchDao.getExpiringBatches(
      pharmacyId,
      daysThreshold: daysThreshold,
    );
  }

  @override
  Future<List<Batche>> getExpiredBatches(String pharmacyId) async {
    return _batchDao.getExpiredBatches(pharmacyId);
  }
}
