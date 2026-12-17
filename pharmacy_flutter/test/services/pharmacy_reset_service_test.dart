import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/backup_platform.dart';
import 'package:pharmacy_flutter/services/backup_service.dart';
import 'package:pharmacy_flutter/services/pharmacy_reset_service.dart';
import 'package:sqlite3/sqlite3.dart';

/// Feature B (comprehensive brief): administrator pharmacy data
/// reset — approved scope, safeguards, and isolation.
///
/// Every test runs against a REAL file-backed SYNTHETIC database in
/// a fresh system-temp directory (the same setup as the backup
/// suite, because the reset's mandatory first step is a VACUUM INTO
/// backup). No real pharmacy data exists anywhere near this file.
void main() {
  late Directory tempRoot;
  late String backupDir;
  late AppDatabase db;
  late AuthDao authDao;
  late AuthorizationService authz;
  late BackupService backupService;
  late PharmacyResetService resetService;

  const pharmacyA = 'pharmacy-a';
  const pharmacyB = 'pharmacy-b';
  const adminA = 'user-admin-a';
  const pharmacistA = 'user-pharm-a';
  const categoryA = 'cat-a';
  const medicineA = 'med-a';
  const supplierA = 'sup-a';
  const patientA = 'pat-a';
  const batchA = 'batch-a';
  const saleA = 'sale-a';
  const saleItemA = 'sale-item-a';
  const prescriptionA = 'rx-a';
  const purchaseA = 'po-a';
  const purchaseItemA = 'po-item-a';
  const receiptA = 'rcpt-a';
  const patientB = 'pat-b';
  const saleB = 'sale-b';

  /// Expected per-table counts for pharmacy A after seeding.
  const expectedCountsA = <String, int>{
    'sale_item_batches': 1,
    'sale_items': 1,
    'payments': 1,
    'sale_idempotency': 1,
    'sales': 1,
    'prescription_items': 1,
    'prescriptions': 1,
    'purchase_receipt_items': 1,
    'purchase_receipts': 1,
    'purchase_items': 1,
    'purchases': 1,
    'inventory_transactions': 1,
    'batches': 1,
    'patients': 1,
  };

  Future<int> rowCount(String table, {String? pharmacyId}) async {
    final rows = await db
        .customSelect(
          pharmacyId == null
              ? 'SELECT COUNT(*) AS c FROM $table'
              : 'SELECT COUNT(*) AS c FROM $table WHERE pharmacy_id = ?',
          variables: pharmacyId == null
              ? const []
              : [drift.Variable.withString(pharmacyId)],
        )
        .get();
    return rows.first.read<int>('c');
  }

  Future<void> seed() async {
    await authDao.insertPharmacy(
      const PharmaciesCompanion(
        id: drift.Value(pharmacyA),
        name: drift.Value('Pharmacy A'),
      ),
    );
    await authDao.insertPharmacy(
      const PharmaciesCompanion(
        id: drift.Value(pharmacyB),
        name: drift.Value('Pharmacy B'),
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
        id: const drift.Value(adminA),
        pharmacyId: const drift.Value(pharmacyA),
        roleId: drift.Value(adminRole.id),
        name: const drift.Value('Admin A'),
        username: const drift.Value('admin-a'),
        passwordHash: const drift.Value('hash'),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: const drift.Value(pharmacistA),
        pharmacyId: const drift.Value(pharmacyA),
        roleId: drift.Value(pharmacistRole.id),
        name: const drift.Value('Pharmacist A'),
        username: const drift.Value('pharm-a'),
        passwordHash: const drift.Value('hash'),
      ),
    );

    // Preserved master data (pharmacy A).
    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value(categoryA),
            pharmacyId: drift.Value(pharmacyA),
            name: drift.Value('Analgesics'),
          ),
        );
    await db
        .into(db.medicines)
        .insert(
          const MedicinesCompanion(
            id: drift.Value(medicineA),
            pharmacyId: drift.Value(pharmacyA),
            categoryId: drift.Value(categoryA),
            name: drift.Value('Paracetamol'),
            dosageForm: drift.Value('Tablet'),
            baseUnit: drift.Value('tablet'),
            sellingPrice: drift.Value(500),
          ),
        );
    await db
        .into(db.suppliers)
        .insert(
          const SuppliersCompanion(
            id: drift.Value(supplierA),
            pharmacyId: drift.Value(pharmacyA),
            name: drift.Value('Supplier A'),
          ),
        );

    // Operational data (pharmacy A) — one row per reset table.
    await db
        .into(db.patients)
        .insert(
          const PatientsCompanion(
            id: drift.Value(patientA),
            pharmacyId: drift.Value(pharmacyA),
            patientNumber: drift.Value('PAT-000001'),
            firstName: drift.Value('Test'),
          ),
        );
    await db
        .into(db.batches)
        .insert(
          const BatchesCompanion(
            id: drift.Value(batchA),
            pharmacyId: drift.Value(pharmacyA),
            medicineId: drift.Value(medicineA),
            batchNumber: drift.Value('B-001'),
            expiryDate: drift.Value('2027-06-01'),
            purchasePrice: drift.Value(300),
            receivedQuantity: drift.Value(100000),
            currentQuantity: drift.Value(90000),
          ),
        );
    await db
        .into(db.sales)
        .insert(
          const SalesCompanion(
            id: drift.Value(saleA),
            pharmacyId: drift.Value(pharmacyA),
            patientId: drift.Value(patientA),
            invoiceNumber: drift.Value('INV-TEST-A'),
            subtotal: drift.Value(500),
            total: drift.Value(500),
            status: drift.Value(SaleStatus.completed),
          ),
        );
    await db
        .into(db.saleItems)
        .insert(
          const SaleItemsCompanion(
            id: drift.Value(saleItemA),
            saleId: drift.Value(saleA),
            medicineId: drift.Value(medicineA),
            quantity: drift.Value(1000),
            unitPrice: drift.Value(500),
            total: drift.Value(500),
          ),
        );
    await db
        .into(db.saleItemBatches)
        .insert(
          const SaleItemBatchesCompanion(
            id: drift.Value('sale-item-batch-a'),
            saleItemId: drift.Value(saleItemA),
            batchId: drift.Value(batchA),
            quantity: drift.Value(1000),
          ),
        );
    await db
        .into(db.payments)
        .insert(
          const PaymentsCompanion(
            id: drift.Value('pay-a'),
            saleId: drift.Value(saleA),
            paymentMethod: drift.Value(PaymentMethod.cash),
            amount: drift.Value(500),
            status: drift.Value(PaymentStatus.completed),
          ),
        );
    await db
        .into(db.saleIdempotency)
        .insert(
          const SaleIdempotencyCompanion(
            id: drift.Value('idem-a'),
            pharmacyId: drift.Value(pharmacyA),
            idempotencyKey: drift.Value('key-a'),
            saleId: drift.Value(saleA),
            status: drift.Value('completed'),
          ),
        );
    await db
        .into(db.prescriptions)
        .insert(
          const PrescriptionsCompanion(
            id: drift.Value(prescriptionA),
            pharmacyId: drift.Value(pharmacyA),
            patientId: drift.Value(patientA),
            prescriptionNumber: drift.Value('RX-000001'),
            prescriberName: drift.Value('Dr Test'),
            prescriptionDate: drift.Value(1700000000000),
            status: drift.Value(PrescriptionStatus.dispensed),
          ),
        );
    await db
        .into(db.prescriptionItems)
        .insert(
          const PrescriptionItemsCompanion(
            id: drift.Value('rx-item-a'),
            prescriptionId: drift.Value(prescriptionA),
            medicineId: drift.Value(medicineA),
            quantityPrescribed: drift.Value(1000),
          ),
        );
    await db
        .into(db.purchases)
        .insert(
          const PurchasesCompanion(
            id: drift.Value(purchaseA),
            pharmacyId: drift.Value(pharmacyA),
            supplierId: drift.Value(supplierA),
            purchaseNumber: drift.Value('PO-000001'),
            status: drift.Value(PurchaseStatus.received),
          ),
        );
    await db
        .into(db.purchaseItems)
        .insert(
          const PurchaseItemsCompanion(
            id: drift.Value(purchaseItemA),
            purchaseId: drift.Value(purchaseA),
            medicineId: drift.Value(medicineA),
            orderedQuantity: drift.Value(100000),
            unitCost: drift.Value(300),
            totalCost: drift.Value(300),
          ),
        );
    await db
        .into(db.purchaseReceipts)
        .insert(
          const PurchaseReceiptsCompanion(
            id: drift.Value(receiptA),
            pharmacyId: drift.Value(pharmacyA),
            purchaseId: drift.Value(purchaseA),
            receiptNumber: drift.Value('RCPT-000001'),
          ),
        );
    await db
        .into(db.purchaseReceiptItems)
        .insert(
          const PurchaseReceiptItemsCompanion(
            id: drift.Value('rcpt-item-a'),
            receiptId: drift.Value(receiptA),
            purchaseItemId: drift.Value(purchaseItemA),
            batchId: drift.Value(batchA),
            quantityReceived: drift.Value(100000),
            unitCost: drift.Value(300),
          ),
        );
    await db
        .into(db.inventoryTransactions)
        .insert(
          const InventoryTransactionsCompanion(
            id: drift.Value('inv-txn-a'),
            pharmacyId: drift.Value(pharmacyA),
            medicineId: drift.Value(medicineA),
            batchId: drift.Value(batchA),
            transactionType: drift.Value(InventoryTransactionType.purchase),
            quantity: drift.Value(100000),
            referenceType: drift.Value(ReferenceType.purchaseReceipt),
            referenceId: drift.Value(receiptA),
          ),
        );

    // A pre-existing audit row (pharmacy A) that must be PRESERVED.
    await db
        .into(db.auditLogs)
        .insert(
          const AuditLogsCompanion(
            id: drift.Value('audit-seed-a'),
            pharmacyId: drift.Value(pharmacyA),
            actorId: drift.Value(adminA),
            action: drift.Value('pharmacy.settings_updated'),
            entityType: drift.Value('pharmacy'),
            entityId: drift.Value(pharmacyA),
            createdAt: drift.Value(1700000000000),
          ),
        );

    // Pharmacy B operational data — must remain untouched.
    await db
        .into(db.patients)
        .insert(
          const PatientsCompanion(
            id: drift.Value(patientB),
            pharmacyId: drift.Value(pharmacyB),
            patientNumber: drift.Value('PAT-000001'),
            firstName: drift.Value('Other'),
          ),
        );
    await db
        .into(db.sales)
        .insert(
          const SalesCompanion(
            id: drift.Value(saleB),
            pharmacyId: drift.Value(pharmacyB),
            invoiceNumber: drift.Value('INV-TEST-B'),
            subtotal: drift.Value(700),
            total: drift.Value(700),
            status: drift.Value(SaleStatus.completed),
          ),
        );
  }

  Future<List<File>> backupFiles() async {
    final dir = Directory(backupDir);
    if (!await dir.exists()) return const [];
    return dir
        .listSync()
        .whereType<File>()
        .where(
          (f) =>
              path.basename(f.path).startsWith('pharmacare-backup-') &&
              f.path.endsWith('.sqlite'),
        )
        .toList();
  }

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('pharmacare-reset-test-');
    backupDir = path.join(tempRoot.path, 'backups');
    final dbFilePath = path.join(tempRoot.path, 'pharmacy_test.sqlite');
    db = AppDatabase(
      NativeDatabase(
        File(dbFilePath),
        setup: (rawDb) {
          rawDb.execute('PRAGMA journal_mode = WAL;');
          rawDb.execute('PRAGMA foreign_keys = ON;');
          rawDb.execute('PRAGMA synchronous = NORMAL;');
        },
      ),
    );
    authDao = AuthDao(db);
    authz = AuthorizationService(authDao);
    final platform = createBackupPlatform();
    final configStore = BackupConfigStore(
      platform: platform,
      documentsPath: () async => tempRoot.path,
    );
    await configStore.save(BackupConfig(directoryPath: backupDir));
    backupService = BackupService(
      db: db,
      authz: authz,
      auditDao: AuditDao(db),
      platform: platform,
      configStore: configStore,
    );
    resetService = PharmacyResetService(
      db,
      authz,
      AuditDao(db),
      backupService,
    );
    await seed();
  });

  tearDown(() async {
    await db.close();
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  group('getResetImpact', () {
    test('reports the seeded per-table counts for an admin', () async {
      final impact = await resetService.getResetImpact(actorId: adminA);
      expect(impact.counts, expectedCountsA);
      expect(impact.total, expectedCountsA.values.fold(0, (a, b) => a + b));
    });

    test('rejects a pharmacist', () async {
      await expectLater(
        resetService.getResetImpact(actorId: pharmacistA),
        throwsA(isA<AuthorizationException>()),
      );
    });
  });

  group('executeReset authorization and confirmation gates', () {
    test('rejects a pharmacist and deletes nothing, no backup', () async {
      await expectLater(
        resetService.executeReset(
          actorId: pharmacistA,
          confirmation: 'RESET',
        ),
        throwsA(isA<AuthorizationException>()),
      );
      expect(await rowCount('sales', pharmacyId: pharmacyA), 1);
      expect(await rowCount('patients', pharmacyId: pharmacyA), 1);
      expect(await backupFiles(), isEmpty);
    });

    test(
      'rejects a wrong confirmation BEFORE any backup or deletion',
      () async {
        for (final bad in ['reset', 'Reset', 'RESET ', ' RESET', '']) {
          await expectLater(
            resetService.executeReset(actorId: adminA, confirmation: bad),
            throwsA(isA<ValidationException>()),
            reason: 'confirmation "$bad" must be rejected',
          );
        }
        // Zero deletions and — critically — no backup was created:
        // the confirmation gate runs before the backup step.
        expect(await rowCount('sales', pharmacyId: pharmacyA), 1);
        expect(await rowCount('batches', pharmacyId: pharmacyA), 1);
        expect(await backupFiles(), isEmpty);
        final impact = await resetService.getResetImpact(actorId: adminA);
        expect(impact.counts, expectedCountsA);
      },
    );
  });

  group('executeReset backup safeguard', () {
    test(
      'aborts with zero deletions when the backup cannot be created',
      () async {
        // Point the backup folder at a path whose parent is a regular
        // FILE: directory creation must fail deterministically on any
        // platform/privilege level.
        final blocker = File(path.join(tempRoot.path, 'blocker'));
        await blocker.writeAsString('not a directory');
        final platform = createBackupPlatform();
        final badStore = BackupConfigStore(
          platform: platform,
          documentsPath: () async => tempRoot.path,
        );
        await badStore.save(
          BackupConfig(directoryPath: path.join(blocker.path, 'backups')),
        );
        final failingBackupService = BackupService(
          db: db,
          authz: authz,
          auditDao: AuditDao(db),
          platform: platform,
          configStore: badStore,
        );
        final failingResetService = PharmacyResetService(
          db,
          authz,
          AuditDao(db),
          failingBackupService,
        );

        await expectLater(
          failingResetService.executeReset(
            actorId: adminA,
            confirmation: 'RESET',
          ),
          throwsA(isA<BackupException>()),
        );

        // Zero deletions: the full impact is still present.
        final impact = await resetService.getResetImpact(actorId: adminA);
        expect(impact.counts, expectedCountsA);
        expect(
          await db.select(db.auditLogs).get().then(
            (rows) =>
                rows.where((r) => r.action == 'pharmacy.data_reset').length,
          ),
          0,
        );
      },
    );
  });

  group('executeReset happy path', () {
    test(
      'deletes the approved scope for the actor pharmacy only, '
      'preserves accounts/config/master data/audit, writes exactly '
      'one reset audit event, and keeps a valid pre-reset backup',
      () async {
        final result = await resetService.executeReset(
          actorId: adminA,
          confirmation: 'RESET',
        );

        // Result counts match the seeded scope exactly.
        expect(result.deletedCounts, expectedCountsA);
        expect(
          result.totalDeleted,
          expectedCountsA.values.fold(0, (a, b) => a + b),
        );

        // Every operational table is empty for pharmacy A.
        for (final table in expectedCountsA.keys) {
          final scoped = const {
            'sales',
            'sale_idempotency',
            'prescriptions',
            'purchases',
            'purchase_receipts',
            'batches',
            'inventory_transactions',
            'patients',
          }.contains(table);
          if (scoped) {
            expect(
              await rowCount(table, pharmacyId: pharmacyA),
              0,
              reason: '$table must be empty for pharmacy A',
            );
          } else {
            // Child tables carry no pharmacy column; pharmacy B has
            // no rows in them either, so a global zero also proves
            // A's rows are gone.
            expect(
              await rowCount(table),
              0,
              reason: '$table must be empty',
            );
          }
        }

        // Preserved: accounts, pharmacies, master data.
        expect(await rowCount('users'), 2);
        expect(await rowCount('pharmacies'), 2);
        expect(await rowCount('roles'), 2);
        expect(await rowCount('medicines'), 1);
        expect(await rowCount('categories'), 1);
        expect(await rowCount('suppliers'), 1);

        // Isolation: pharmacy B's operational data is untouched.
        expect(await rowCount('patients', pharmacyId: pharmacyB), 1);
        expect(await rowCount('sales', pharmacyId: pharmacyB), 1);

        // Audit history preserved + exactly one reset event with the
        // deleted counts (and nothing else sensitive) as payload.
        final auditRows = await db.select(db.auditLogs).get();
        expect(
          auditRows.where((r) => r.id == 'audit-seed-a').length,
          1,
          reason: 'pre-existing audit history must be preserved',
        );
        final resetRows = auditRows
            .where((r) => r.action == 'pharmacy.data_reset')
            .toList();
        expect(resetRows, hasLength(1));
        final resetRow = resetRows.single;
        expect(resetRow.pharmacyId, pharmacyA);
        expect(resetRow.actorId, adminA);
        expect(resetRow.entityType, 'pharmacy');
        final payload =
            jsonDecode(resetRow.newValues!) as Map<String, dynamic>;
        expect(payload['deletedCounts'], expectedCountsA);
        expect(payload['backupFileName'], result.backupFileName);

        // Referential integrity holds after the deletion.
        final fkViolations = await db
            .customSelect('PRAGMA foreign_key_check')
            .get();
        expect(fkViolations, isEmpty);

        // The pre-reset backup exists, validates, and actually
        // contains the pre-reset data (it is a real recovery point,
        // and the reset never deletes it).
        expect(await File(result.backupPath).exists(), isTrue);
        final validation = await backupService.validateBackupFile(
          result.backupPath,
        );
        expect(validation.valid, isTrue);
        final backupDb = sqlite3.open(result.backupPath);
        try {
          final salesInBackup = backupDb
              .select(
                'SELECT COUNT(*) AS c FROM sales WHERE pharmacy_id = ?',
                [pharmacyA],
              )
              .first['c'];
          expect(salesInBackup, 1);
        } finally {
          backupDb.dispose();
        }

        // A second impact check confirms the pharmacy is now empty.
        final after = await resetService.getResetImpact(actorId: adminA);
        expect(after.total, 0);
      },
    );
  });
}
