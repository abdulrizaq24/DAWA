import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/database/database.dart';
import 'authorization_service.dart';
import 'backup_service.dart';

/// Row counts for a pharmacy data reset, keyed by table name in
/// deletion order. Produced by [PharmacyResetService.getResetImpact]
/// (what WOULD be deleted) and carried in
/// [PharmacyResetResult.deletedCounts] (what WAS deleted).
class PharmacyResetImpact {
  final Map<String, int> counts;

  const PharmacyResetImpact(this.counts);

  /// Total records across every reset table.
  int get total => counts.values.fold(0, (sum, n) => sum + n);

  int operator [](String table) => counts[table] ?? 0;
}

/// Outcome of a completed [PharmacyResetService.executeReset]: the
/// per-table deleted counts plus the verified pre-reset backup that
/// was created before anything was deleted. The backup is NEVER
/// deleted by the reset.
class PharmacyResetResult {
  final Map<String, int> deletedCounts;
  final String backupFileName;
  final String backupPath;
  final int backupSizeBytes;

  const PharmacyResetResult({
    required this.deletedCounts,
    required this.backupFileName,
    required this.backupPath,
    required this.backupSizeBytes,
  });

  int get totalDeleted => deletedCounts.values.fold(0, (sum, n) => sum + n);
}

/// Administrator pharmacy data reset (Comprehensive brief, Feature B;
/// scope explicitly approved by the user 2026-11-20).
///
/// DELETES the acting pharmacy's operational/transactional records:
/// sales (+ items, batch allocations, payments, idempotency records),
/// prescriptions (+ items), purchases (+ items, receipts, receipt
/// items), stock batches, inventory transactions, and patients.
///
/// PRESERVES: user accounts (including the Admin), roles, the
/// pharmacy identity and configuration, medicines, categories,
/// medicine packages, suppliers, and the audit history.
///
/// Safeguards, in execution order:
/// 1. [Permission.resetPharmacyData] (Admin only) is required for
///    both the impact preview and the reset itself.
/// 2. The typed confirmation must be exactly `RESET`; anything else
///    is rejected BEFORE any backup is created or any row deleted.
/// 3. A backup is created first through [BackupService] (trigger
///    [BackupTrigger.preReset]) and the produced file is re-validated
///    through [BackupService.validateBackupFile]. Any failure aborts
///    the reset with zero deletions.
/// 4. All deletions run in ONE database transaction, children before
///    parents, scoped to the actor's pharmacy — another pharmacy's
///    rows are never touched.
/// 5. After the transaction commits, exactly one `pharmacy.data_reset`
///    audit event is written with the deleted counts (counts only —
///    no record contents) and the backup file name.
///
/// The reset is only ever run by an administrator against their own
/// pharmacy from the Settings UI; development and tests exercise it
/// exclusively against synthetic databases.
class PharmacyResetService {
  final AppDatabase _db;
  final AuthorizationService _authz;
  final IAuditDao _auditDao;
  final BackupService _backupService;

  const PharmacyResetService(
    this._db,
    this._authz,
    this._auditDao,
    this._backupService,
  );

  /// The exact typed confirmation the administrator must supply.
  static const String confirmationWord = 'RESET';

  /// Audit action recorded for a completed reset.
  static const String auditAction = 'pharmacy.data_reset';

  /// Per-table row counts that [executeReset] would delete for the
  /// actor's pharmacy. Requires [Permission.resetPharmacyData].
  Future<PharmacyResetImpact> getResetImpact({
    required String actorId,
  }) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.resetPharmacyData,
    );
    final scope = await _collectScope(actor.user.pharmacyId);
    return PharmacyResetImpact(scope.counts);
  }

  /// Executes the reset under the safeguards in the class docs.
  ///
  /// Throws [AuthorizationException] for a non-admin actor,
  /// [ValidationException] (code `resetConfirmationMismatch`) for a
  /// confirmation other than exactly `RESET`, and [BackupException]
  /// when the pre-reset backup cannot be created or validated — in
  /// every failure case before the deletion transaction, so the
  /// database is left untouched.
  Future<PharmacyResetResult> executeReset({
    required String actorId,
    required String confirmation,
  }) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.resetPharmacyData,
    );
    if (confirmation != confirmationWord) {
      throw const ValidationException(
        'The reset confirmation must be exactly "RESET".',
        'resetConfirmationMismatch',
      );
    }
    final pharmacyId = actor.user.pharmacyId;

    // Backup FIRST. BackupService validates the snapshot at creation
    // and discards it on failure; the produced file is additionally
    // re-validated here through the on-demand validation path before
    // a single row is deleted.
    final backup = await _backupService.createBackup(
      actorId: actorId,
      trigger: BackupTrigger.preReset,
    );
    final validation = await _backupService.validateBackupFile(backup.path);
    if (!validation.valid) {
      throw BackupException(
        'The pre-reset backup failed validation, so the reset was '
        'aborted and nothing was deleted: '
        '${validation.error ?? 'unknown error'}',
      );
    }

    // ONE transaction for the whole deletion set: the pharmacy is
    // either fully reset or not reset at all.
    final deleted = await _db.transaction(() async {
      final scope = await _collectScope(pharmacyId);
      return _deleteScope(pharmacyId, scope);
    });

    // Audit AFTER the commit, into the preserved audit history:
    // counts only, never record contents.
    await _auditDao.insert(
      AuditLogsCompanion(
        id: Value(UuidGenerator.v4()),
        pharmacyId: Value(pharmacyId),
        actorId: Value(actorId),
        action: const Value(auditAction),
        entityType: const Value('pharmacy'),
        entityId: Value(pharmacyId),
        newValues: Value(
          jsonEncode({
            'deletedCounts': deleted,
            'totalDeleted': deleted.values.fold(0, (sum, n) => sum + n),
            'backupFileName': backup.fileName,
          }),
        ),
        createdAt: Value(nowMs()),
      ),
    );

    return PharmacyResetResult(
      deletedCounts: deleted,
      backupFileName: backup.fileName,
      backupPath: backup.path,
      backupSizeBytes: backup.sizeBytes,
    );
  }

  /// The pharmacy-scoped row set the reset operates on: parent id
  /// lists (needed to scope child-table deletes) plus the count of
  /// every table the reset deletes, keyed in deletion order. The
  /// counts are computed with exactly the same scoping as the
  /// deletes, so the impact preview cannot disagree with the reset.
  Future<_ResetScope> _collectScope(String pharmacyId) async {
    final saleIds = [
      for (final row in await (_db.select(
        _db.sales,
      )..where((t) => t.pharmacyId.equals(pharmacyId))).get())
        row.id,
    ];
    final saleItemIds = saleIds.isEmpty
        ? const <String>[]
        : [
            for (final row in await (_db.select(
              _db.saleItems,
            )..where((t) => t.saleId.isIn(saleIds))).get())
              row.id,
          ];
    final prescriptionIds = [
      for (final row in await (_db.select(
        _db.prescriptions,
      )..where((t) => t.pharmacyId.equals(pharmacyId))).get())
        row.id,
    ];
    final purchaseIds = [
      for (final row in await (_db.select(
        _db.purchases,
      )..where((t) => t.pharmacyId.equals(pharmacyId))).get())
        row.id,
    ];
    final receiptIds = [
      for (final row in await (_db.select(
        _db.purchaseReceipts,
      )..where((t) => t.pharmacyId.equals(pharmacyId))).get())
        row.id,
    ];

    Future<int> childCount<T>(
      Future<List<T>> Function() query,
      bool skip,
    ) async => skip ? 0 : (await query()).length;

    final counts = <String, int>{
      'sale_item_batches': await childCount(
        () => (_db.select(
          _db.saleItemBatches,
        )..where((t) => t.saleItemId.isIn(saleItemIds))).get(),
        saleItemIds.isEmpty,
      ),
      'sale_items': saleItemIds.length,
      'payments': await childCount(
        () =>
            (_db.select(_db.payments)..where((t) => t.saleId.isIn(saleIds)))
                .get(),
        saleIds.isEmpty,
      ),
      'sale_idempotency': await childCount(
        () => (_db.select(
          _db.saleIdempotency,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).get(),
        false,
      ),
      'sales': saleIds.length,
      'prescription_items': await childCount(
        () => (_db.select(
          _db.prescriptionItems,
        )..where((t) => t.prescriptionId.isIn(prescriptionIds))).get(),
        prescriptionIds.isEmpty,
      ),
      'prescriptions': prescriptionIds.length,
      'purchase_receipt_items': await childCount(
        () => (_db.select(
          _db.purchaseReceiptItems,
        )..where((t) => t.receiptId.isIn(receiptIds))).get(),
        receiptIds.isEmpty,
      ),
      'purchase_receipts': receiptIds.length,
      'purchase_items': await childCount(
        () => (_db.select(
          _db.purchaseItems,
        )..where((t) => t.purchaseId.isIn(purchaseIds))).get(),
        purchaseIds.isEmpty,
      ),
      'purchases': purchaseIds.length,
      'inventory_transactions': await childCount(
        () => (_db.select(
          _db.inventoryTransactions,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).get(),
        false,
      ),
      'batches': await childCount(
        () => (_db.select(
          _db.batches,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).get(),
        false,
      ),
      'patients': await childCount(
        () => (_db.select(
          _db.patients,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).get(),
        false,
      ),
    };

    return _ResetScope(
      saleIds: saleIds,
      saleItemIds: saleItemIds,
      prescriptionIds: prescriptionIds,
      purchaseIds: purchaseIds,
      receiptIds: receiptIds,
      counts: counts,
    );
  }

  /// Deletes the scoped rows in FK-safe order (children before
  /// parents) and returns the ACTUAL deleted counts, keyed like
  /// [_collectScope]. Must be called inside the reset transaction.
  Future<Map<String, int>> _deleteScope(
    String pharmacyId,
    _ResetScope scope,
  ) async {
    final deleted = <String, int>{};

    deleted['sale_item_batches'] = scope.saleItemIds.isEmpty
        ? 0
        : await (_db.delete(
            _db.saleItemBatches,
          )..where((t) => t.saleItemId.isIn(scope.saleItemIds))).go();
    deleted['sale_items'] = scope.saleItemIds.isEmpty
        ? 0
        : await (_db.delete(
            _db.saleItems,
          )..where((t) => t.id.isIn(scope.saleItemIds))).go();
    deleted['payments'] = scope.saleIds.isEmpty
        ? 0
        : await (_db.delete(
            _db.payments,
          )..where((t) => t.saleId.isIn(scope.saleIds))).go();
    deleted['sale_idempotency'] =
        await (_db.delete(
          _db.saleIdempotency,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).go();
    deleted['sales'] =
        await (_db.delete(
          _db.sales,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).go();

    deleted['prescription_items'] = scope.prescriptionIds.isEmpty
        ? 0
        : await (_db.delete(
            _db.prescriptionItems,
          )..where((t) => t.prescriptionId.isIn(scope.prescriptionIds))).go();
    deleted['prescriptions'] =
        await (_db.delete(
          _db.prescriptions,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).go();

    deleted['purchase_receipt_items'] = scope.receiptIds.isEmpty
        ? 0
        : await (_db.delete(
            _db.purchaseReceiptItems,
          )..where((t) => t.receiptId.isIn(scope.receiptIds))).go();
    deleted['purchase_receipts'] =
        await (_db.delete(
          _db.purchaseReceipts,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).go();
    deleted['purchase_items'] = scope.purchaseIds.isEmpty
        ? 0
        : await (_db.delete(
            _db.purchaseItems,
          )..where((t) => t.purchaseId.isIn(scope.purchaseIds))).go();
    deleted['purchases'] =
        await (_db.delete(
          _db.purchases,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).go();

    deleted['inventory_transactions'] =
        await (_db.delete(
          _db.inventoryTransactions,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).go();
    deleted['batches'] =
        await (_db.delete(
          _db.batches,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).go();
    deleted['patients'] =
        await (_db.delete(
          _db.patients,
        )..where((t) => t.pharmacyId.equals(pharmacyId))).go();

    return deleted;
  }
}

/// The pharmacy-scoped id lists and counts one reset operates on.
class _ResetScope {
  final List<String> saleIds;
  final List<String> saleItemIds;
  final List<String> prescriptionIds;
  final List<String> purchaseIds;
  final List<String> receiptIds;
  final Map<String, int> counts;

  const _ResetScope({
    required this.saleIds,
    required this.saleItemIds,
    required this.prescriptionIds,
    required this.purchaseIds,
    required this.receiptIds,
    required this.counts,
  });
}
