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
import '../data/daos/purchase_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';
import 'authorization_service.dart';
import 'pricing_service.dart';

class CreatePurchaseItemInput {
  final String medicineId;
  final double orderedQuantity;
  final double unitCost;

  const CreatePurchaseItemInput({
    required this.medicineId,
    required this.orderedQuantity,
    required this.unitCost,
  });

  double get totalCost => orderedQuantity * unitCost;
}

class ReceiveItemInput {
  final String purchaseItemId;
  final String medicineId;
  final String batchNumber;
  final DateTime expiryDate;
  final double quantityReceived;
  final double unitCost;

  const ReceiveItemInput({
    required this.purchaseItemId,
    required this.medicineId,
    required this.batchNumber,
    required this.expiryDate,
    required this.quantityReceived,
    required this.unitCost,
  });
}

abstract class IPurchaseService {
  Future<PurchaseWithDetails> createPurchaseOrder({
    required String pharmacyId,
    required String supplierId,
    required String createdById,
    required List<CreatePurchaseItemInput> items,
    DateTime? expectedDate,
    String? notes,
  });

  Future<void> receiveGoods({
    required String purchaseId,
    required String pharmacyId,
    required String receiptNumber,
    required String receivedById,
    required List<ReceiveItemInput> items,
    String? notes,
  });

  Future<void> cancelPurchaseOrder({
    required String purchaseId,
    required String cancelledById,
    required String reason,
  });
}

class PurchaseService implements IPurchaseService {
  final AppDatabase _db;
  final IPurchaseDao _purchaseDao;
  final IBatchDao _batchDao;
  final IInventoryDao _inventoryDao;

  const PurchaseService(
    this._db,
    this._purchaseDao,
    this._batchDao,
    this._inventoryDao,
  );

  /// Service-layer authorization guard, built from the same database so
  /// the constructor contract stays unchanged.
  AuthorizationService get _authz => AuthorizationService(AuthDao(_db));

  /// Audit writer, built from the same database (constructor contract
  /// unchanged), mirroring the Item 1 user-management audit pattern.
  IAuditDao get _auditDao => AuditDao(_db);

  /// Automatic Selling Price recalculation, built the same way; its
  /// `recalculateInTransaction` joins the receiving transaction.
  PricingService get _pricing =>
      PricingService(_db, AuthDao(_db), AuditDao(_db));

  String _generatePoNumber() {
    final now = DateTime.now();
    final dateStr = DateFormat('yyyyMMdd').format(now);
    final randomPart = UuidGenerator.v4().substring(0, 5).toUpperCase();
    return 'PO-$dateStr-$randomPart';
  }

  @override
  Future<PurchaseWithDetails> createPurchaseOrder({
    required String pharmacyId,
    required String supplierId,
    required String createdById,
    required List<CreatePurchaseItemInput> items,
    DateTime? expectedDate,
    String? notes,
  }) async {
    await _authz.requirePermission(createdById, Permission.createPurchaseOrder);
    if (items.isEmpty) {
      throw const ValidationException('The purchase order cannot be empty.');
    }

    double totalAmount = 0.0;
    for (final item in items) {
      if (item.orderedQuantity <= 0) {
        throw const ValidationException(
          'Ordered quantity must be greater than 0.',
        );
      }
      totalAmount += item.totalCost;
    }

    final purchaseId = UuidGenerator.v4();
    final poNumber = _generatePoNumber();

    return _db.transaction(() async {
      await _purchaseDao.insertPurchase(
        PurchasesCompanion(
          id: Value(purchaseId),
          pharmacyId: Value(pharmacyId),
          supplierId: Value(supplierId),
          createdById: Value(createdById),
          purchaseNumber: Value(poNumber),
          status: const Value(PurchaseStatus.ordered),
          purchaseDate: Value(nowMs()),
          expectedDate: Value(
            expectedDate == null ? null : dateTimeToMs(expectedDate),
          ),
          totalAmount: Value(ScaledValueConverter.moneyToStorage(totalAmount)),
          notes: Value(notes),
          createdAt: Value(nowMs()),
          updatedAt: Value(nowMs()),
        ),
      );

      final companions = items.map((i) {
        return PurchaseItemsCompanion(
          id: Value(UuidGenerator.v4()),
          purchaseId: Value(purchaseId),
          medicineId: Value(i.medicineId),
          orderedQuantity: Value(
            ScaledValueConverter.quantityToStorage(i.orderedQuantity),
          ),
          unitCost: Value(ScaledValueConverter.moneyToStorage(i.unitCost)),
          totalCost: Value(ScaledValueConverter.moneyToStorage(i.totalCost)),
          createdAt: Value(nowMs()),
          updatedAt: Value(nowMs()),
        );
      }).toList();

      await _purchaseDao.insertPurchaseItems(companions);

      final result = await _purchaseDao.getById(purchaseId);
      return result!;
    });
  }

  @override
  Future<void> receiveGoods({
    required String purchaseId,
    required String pharmacyId,
    required String receiptNumber,
    required String receivedById,
    required List<ReceiveItemInput> items,
    String? notes,
  }) async {
    await _authz.requirePermission(receivedById, Permission.receiveGoods);
    if (items.isEmpty) {
      throw const ValidationException(
        'The received goods list cannot be empty.',
      );
    }

    // All reads that drive validation happen INSIDE the transaction, so a
    // concurrent receipt/cancellation cannot slip between the check and
    // the writes (review 02, M4).
    await _db.transaction(() async {
      final purchase = await _purchaseDao.getById(purchaseId);
      if (purchase == null) {
        throw const NotFoundException('Purchase order not found.');
      }

      if (purchase.purchase.status == PurchaseStatus.received ||
          purchase.purchase.status == PurchaseStatus.cancelled ||
          purchase.purchase.status ==
              PurchaseStatus.partiallyReceivedAndCancelled) {
        throw BusinessLogicException(
          'Purchase order with status ${purchase.purchase.status.name} cannot receive goods.',
        );
      }

      final existingReceipts = await _purchaseDao.getReceiptItemsForPurchase(
        purchaseId,
      );

      // Hitung total yang sudah diterima per item sebelumnya
      final receivedTotals = <String, double>{};
      for (final rItem in existingReceipts) {
        receivedTotals[rItem.purchaseItemId] =
            (receivedTotals[rItem.purchaseItemId] ?? 0.0) +
            ScaledValueConverter.storageToQuantity(rItem.quantityReceived);
      }

      final receiptId = UuidGenerator.v4();
      await _purchaseDao.insertReceipt(
        PurchaseReceiptsCompanion(
          id: Value(receiptId),
          pharmacyId: Value(pharmacyId),
          purchaseId: Value(purchaseId),
          createdById: Value(receivedById),
          receiptNumber: Value(receiptNumber.trim()),
          receivedAt: Value(nowMs()),
          notes: Value(notes?.trim()),
          createdAt: Value(nowMs()),
        ),
      );

      final receiptItemCompanions = <PurchaseReceiptItemsCompanion>[];
      final affectedMedicineIds = <String>{};

      for (final recItem in items) {
        if (recItem.quantityReceived <= 0) continue;

        // Validasi tidak melebihi pesanan
        final poItem = purchase.items.firstWhere(
          (it) => it.item.id == recItem.purchaseItemId,
          orElse: () => throw NotFoundException(
            'Purchase item ${recItem.purchaseItemId} not found in this '
            'purchase order.',
          ),
        );
        // The received medicine must be the medicine that was ordered for
        // this line — never trust the caller's medicineId blindly, or stock
        // lands on the wrong medicine (review 02, M3).
        if (recItem.medicineId != poItem.medicine.id) {
          throw ValidationException(
            'Received medicine does not match the ordered medicine for '
            '${poItem.medicine.name}.',
          );
        }
        final alreadyReceived = receivedTotals[recItem.purchaseItemId] ?? 0.0;
        final totalAfterThis = alreadyReceived + recItem.quantityReceived;

        if (totalAfterThis >
            ScaledValueConverter.storageToQuantity(
              poItem.item.orderedQuantity,
            )) {
          throw ValidationException(
            'Received quantity exceeds the remaining order quantity for ${poItem.medicine.name}.',
          );
        }
        receivedTotals[recItem.purchaseItemId] = totalAfterThis;

        // Cari atau buat Batch
        final existingBatch =
            await (_db.select(_db.batches)..where(
                  (tbl) =>
                      tbl.pharmacyId.equals(pharmacyId) &
                      tbl.medicineId.equals(recItem.medicineId) &
                      tbl.batchNumber.equals(recItem.batchNumber.trim()),
                ))
                .getSingleOrNull();

        String batchId;
        if (existingBatch != null) {
          // Same batch number but a different expiry *date* means this is a
          // different physical batch — silently keeping the old expiry
          // would poison FEFO ordering (review 02, M3). Compared date-only
          // so re-receiving the same batch later the same day still works.
          final existingExpiry = expiryStringToDate(existingBatch.expiryDate);
          final newExpiry = recItem.expiryDate;
          if (existingExpiry.year != newExpiry.year ||
              existingExpiry.month != newExpiry.month ||
              existingExpiry.day != newExpiry.day) {
            throw ValidationException(
              'Batch ${recItem.batchNumber} already exists with expiry '
              '${existingBatch.expiryDate}, but this receipt says '
              '${dateToExpiryString(newExpiry)}. Use a distinct batch number '
              'for the new expiry date.',
            );
          }
          batchId = existingBatch.id;
          final receivedStorage = ScaledValueConverter.quantityToStorage(
            recItem.quantityReceived,
          );
          final newQty = existingBatch.currentQuantity + receivedStorage;
          final newRecQty = existingBatch.receivedQuantity + receivedStorage;
          await (_db.update(
            _db.batches,
          )..where((tbl) => tbl.id.equals(batchId))).write(
            BatchesCompanion(
              currentQuantity: Value(newQty),
              receivedQuantity: Value(newRecQty),
              updatedAt: Value(nowMs()),
            ),
          );
        } else {
          batchId = UuidGenerator.v4();
          await _batchDao.insert(
            BatchesCompanion(
              id: Value(batchId),
              pharmacyId: Value(pharmacyId),
              medicineId: Value(recItem.medicineId),
              batchNumber: Value(recItem.batchNumber.trim()),
              expiryDate: Value(dateToExpiryString(recItem.expiryDate)),
              purchasePrice: Value(
                ScaledValueConverter.moneyToStorage(recItem.unitCost),
              ),
              receivedQuantity: Value(
                ScaledValueConverter.quantityToStorage(
                  recItem.quantityReceived,
                ),
              ),
              currentQuantity: Value(
                ScaledValueConverter.quantityToStorage(
                  recItem.quantityReceived,
                ),
              ),
              receivedAt: Value(nowMs()),
              createdAt: Value(nowMs()),
              updatedAt: Value(nowMs()),
            ),
          );
        }

        receiptItemCompanions.add(
          PurchaseReceiptItemsCompanion(
            id: Value(UuidGenerator.v4()),
            receiptId: Value(receiptId),
            purchaseItemId: Value(recItem.purchaseItemId),
            batchId: Value(batchId),
            quantityReceived: Value(
              ScaledValueConverter.quantityToStorage(recItem.quantityReceived),
            ),
            unitCost: Value(
              ScaledValueConverter.moneyToStorage(recItem.unitCost),
            ),
            createdAt: Value(nowMs()),
          ),
        );

        // Record audit InventoryTransaction (PURCHASE mutasi masuk)
        await _inventoryDao.recordTransaction(
          InventoryTransactionsCompanion(
            id: Value(UuidGenerator.v4()),
            pharmacyId: Value(pharmacyId),
            medicineId: Value(recItem.medicineId),
            batchId: Value(batchId),
            transactionType: const Value(InventoryTransactionType.purchase),
            quantity: Value(
              ScaledValueConverter.quantityToStorage(recItem.quantityReceived),
            ),
            referenceType: const Value(ReferenceType.purchaseReceipt),
            referenceId: Value(receiptId),
            reason: Value('Purchase Order Receipt ${purchase.purchase.purchaseNumber}'),
            createdById: Value(receivedById),
            createdAt: Value(nowMs()),
          ),
        );
        affectedMedicineIds.add(recItem.medicineId);
      }

      await _purchaseDao.insertReceiptItems(receiptItemCompanions);

      // Automatic Selling Price: the receipts above changed the
      // remaining stock (new batches and top-ups), so each affected
      // medicine is repriced from its full remaining stock — inside
      // this same transaction. Override-flagged medicines are
      // skipped by the service.
      for (final medicineId in affectedMedicineIds) {
        await _pricing.recalculateInTransaction(
          pharmacyId: pharmacyId,
          medicineId: medicineId,
        );
      }

      // Cek apakah seluruh item di PO sudah lengkap diterima
      bool isAllCompleted = true;
      for (final poItem in purchase.items) {
        final totalRec = receivedTotals[poItem.item.id] ?? 0.0;
        if (totalRec <
            ScaledValueConverter.storageToQuantity(
              poItem.item.orderedQuantity,
            )) {
          isAllCompleted = false;
          break;
        }
      }

      final nextStatus = isAllCompleted
          ? PurchaseStatus.received
          : PurchaseStatus.partiallyReceived;

      await _purchaseDao.updateStatus(purchaseId, nextStatus);
    });
  }

  /// Cancels a purchase order that is still [PurchaseStatus.draft],
  /// [PurchaseStatus.ordered], or [PurchaseStatus.partiallyReceived].
  /// Admin only (Permission.cancelPurchaseOrder).
  ///
  /// Cancellation closes only the OUTSTANDING authorized balance: the
  /// terminal status blocks any further receiving (see the receiveGoods
  /// guard). Quantities already received, their receipt rows, batches,
  /// and stock are deliberately NOT reversed or modified.
  ///
  /// Terminal status: a partially received order lands on the distinct
  /// [PurchaseStatus.partiallyReceivedAndCancelled] ("Partially received
  /// and cancelled") so it stays distinguishable from both a fully
  /// received order and an order cancelled before any receipt; draft and
  /// ordered orders land on [PurchaseStatus.cancelled].
  ///
  /// The status re-read, validation, status update, and audit insert all
  /// run inside ONE transaction — the same serialization boundary
  /// receiveGoods uses — so a concurrent receive/cancel pair (or a
  /// repeated cancel) resolves to exactly one winner: the loser re-reads
  /// the new status inside its own transaction and is rejected, leaving
  /// no partial state and no duplicate audit row.
  @override
  Future<void> cancelPurchaseOrder({
    required String purchaseId,
    required String cancelledById,
    required String reason,
  }) async {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw const BusinessLogicException(
        'A cancellation reason is required.',
      );
    }
    await _authz.requirePermission(
      cancelledById,
      Permission.cancelPurchaseOrder,
    );

    await _db.transaction(() async {
      final existing = await _purchaseDao.getById(purchaseId);
      if (existing == null) {
        throw const NotFoundException('Purchase order not found.');
      }

      final previousStatus = existing.purchase.status;
      if (previousStatus != PurchaseStatus.draft &&
          previousStatus != PurchaseStatus.ordered &&
          previousStatus != PurchaseStatus.partiallyReceived) {
        throw BusinessLogicException(
          'Purchase order with status ${previousStatus.name} cannot be cancelled.',
        );
      }

      final newStatus = previousStatus == PurchaseStatus.partiallyReceived
          ? PurchaseStatus.partiallyReceivedAndCancelled
          : PurchaseStatus.cancelled;

      await _purchaseDao.updateStatus(purchaseId, newStatus);

      await _auditDao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(existing.purchase.pharmacyId),
          actorId: Value(cancelledById),
          action: const Value('purchase_order.cancelled'),
          entityType: const Value('purchase_order'),
          entityId: Value(purchaseId),
          newValues: Value(
            jsonEncode({
              'previousStatus': previousStatus.name,
              'newStatus': newStatus.name,
              'reason': trimmedReason,
            }),
          ),
          createdAt: Value(nowMs()),
        ),
      );
    });
  }
}
