import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/backup_platform.dart';
import 'package:pharmacy_flutter/services/backup_service.dart';
import 'package:pharmacy_flutter/services/restore_service.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

import '../support/sales_pin_test_helper.dart';

void _walSetup(sql.Database rawDb) {
  rawDb.execute('PRAGMA journal_mode = WAL;');
  rawDb.execute('PRAGMA foreign_keys = ON;');
  rawDb.execute('PRAGMA synchronous = NORMAL;');
}

/// Minimal [DatabaseReloader] over the canonical temp file, mirroring
/// the restore suite's harness: close + reopen the same file.
class _FileReloader implements DatabaseReloader {
  final String dbPath;
  AppDatabase current;
  bool _closed = false;

  _FileReloader(this.current, this.dbPath);

  @override
  Future<void> closeCurrent() async {
    if (_closed) return;
    _closed = true;
    await current.close();
  }

  @override
  Future<AppDatabase> reopen() async {
    current = AppDatabase(NativeDatabase(File(dbPath), setup: _walSetup));
    _closed = false;
    return current;
  }
}

/// C-7 (Feature 3) persistence proof for the bank transfer reference.
///
/// The reference is demonstrated — against a REAL file-backed SQLite
/// database, through the REAL services — to be:
///  1. stored in the database file itself (raw sqlite3 read of the
///     file after the app database is closed), in
///     payments.transaction_reference;
///  2. linked to the correct sale (payments.sale_id == sales.id);
///  3. written transactionally (a failed, wrong-PIN sale writes no
///     payment row at all);
///  4. readable after a full close/reopen ("application restart");
///  5. preserved through a real backup -> restore round trip;
///  6. nullable, so payments recorded before the feature (or without
///     a reference) read back NULL.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const reference = 'TRX-PERSIST-001';

  late Directory tempRoot;
  late String dbFilePath;
  late AppDatabase db;
  late SaleService saleService;
  late _FileReloader reloader;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final sellerId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();

  Future<void> seed(AppDatabase target) async {
    final authDao = AuthDao(target);
    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Persistence Pharmacy'),
        timezone: const drift.Value('Africa/Khartoum'),
      ),
    );
    final pharmacy = await (target.select(
      target.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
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
        id: drift.Value(sellerId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(pharmacistRole.id),
        name: const drift.Value('Seller'),
        username: const drift.Value('seller'),
        passwordHash: const drift.Value('hash'),
      ),
    );
    await target
        .into(target.categories)
        .insert(
          CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('General'),
          ),
        );
    await target
        .into(target.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(medicineId),
            pharmacyId: drift.Value(pharmacyId),
            categoryId: drift.Value(categoryId),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(100)),
          ),
        );
    await BatchDao(target).insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: const drift.Value('PERSIST-001'),
        expiryDate: drift.Value(
          PharmacyTime.expiryDatePlusDays(
            PharmacyTime.todayExpiryString(),
            365,
          ),
        ),
        purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(70)),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(100),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(100),
        ),
      ),
    );
    await SalesPinTestHelper.setPin(target, sellerId);
  }

  Future<SaleWithDetails> sellWithReference(
    AppDatabase target, {
    String? ref = reference,
    String pin = SalesPinTestHelper.defaultPin,
  }) {
    final service = SaleService(
      target,
      SaleDao(target),
      BatchDao(target),
      InventoryDao(target),
    );
    return service.createSale(
      pharmacyId: pharmacyId,
      salesPin: pin,
      items: [
        SaleCartItemInput(
          medicineId: medicineId,
          medicineName: 'Paracetamol 500mg',
          quantity: 1,
          unitPrice: 100,
        ),
      ],
      payment: SalePaymentInput(
        method: PaymentMethod.bankTransfer,
        amount: 100,
        transactionReference: ref,
      ),
    );
  }

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp(
      'transfer-reference-persistence-',
    );
    dbFilePath = path.join(tempRoot.path, 'pharmacy_offline_v2.sqlite');
    db = AppDatabase(NativeDatabase(File(dbFilePath), setup: _walSetup));
    reloader = _FileReloader(db, dbFilePath);
    await seed(db);
    saleService = SaleService(db, SaleDao(db), BatchDao(db), InventoryDao(db));
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    try {
      await reloader.current.close();
    } on Object {
      // Already closed by a test body; nothing to do.
    }
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test(
    'stored in the SQLite file, in payments.transaction_reference, '
    'linked to the sale; a failed sale writes no payment (transactional)',
    () async {
      // Transactional proof: a wrong-PIN attempt aborts the whole
      // sale transaction — no sale row, no payment row.
      await expectLater(
        sellWithReference(db, pin: SalesPinTestHelper.unmatchedPin),
        throwsA(anything),
      );
      expect(await db.select(db.payments).get(), isEmpty);
      expect(await db.select(db.sales).get(), isEmpty);

      final result = await sellWithReference(db);
      final saleId = result.sale.id;

      // Drift-level read of the payment row.
      final payments = await db.select(db.payments).get();
      expect(payments, hasLength(1));
      final payment = payments.single;
      expect(payment.saleId, saleId);
      expect(payment.paymentMethod, PaymentMethod.bankTransfer);
      expect(payment.status, PaymentStatus.completed);
      expect(payment.transactionReference, reference);

      // SaleWithDetails — the object every detail/history surface
      // consumes — carries the reference.
      final details = await SaleDao(db).getById(saleId);
      expect(details!.payments.single.transactionReference, reference);

      // Raw-file proof: close the app database (checkpoints the WAL),
      // then read the FILE with plain sqlite3 — no Drift, no cache.
      await db.close();
      final raw = sql.sqlite3.open(dbFilePath, mode: sql.OpenMode.readOnly);
      try {
        final rows = raw.select(
          'SELECT p.transaction_reference AS ref, p.sale_id AS sale_id, '
          's.id AS joined_sale_id FROM payments p '
          'JOIN sales s ON s.id = p.sale_id',
        );
        expect(rows, hasLength(1));
        expect(rows.single['ref'], reference);
        expect(rows.single['sale_id'], saleId);
        expect(rows.single['joined_sale_id'], saleId);

        // The column is nullable, so pre-feature payments hold NULL.
        final columns = raw.select('PRAGMA table_info(payments)');
        final refColumn = columns.singleWhere(
          (c) => c['name'] == 'transaction_reference',
        );
        expect(refColumn['type'], 'TEXT');
        expect(refColumn['notnull'], 0);
      } finally {
        raw.dispose();
      }
    },
  );

  test('survives a full close and reopen of the database file', () async {
    final result = await sellWithReference(db);
    final saleId = result.sale.id;

    // "Restart": close the database completely, open a brand-new
    // AppDatabase over the same file, and read the sale back.
    await db.close();
    final reopened = AppDatabase(
      NativeDatabase(File(dbFilePath), setup: _walSetup),
    );
    reloader.current = reopened;
    final details = await SaleDao(reopened).getById(saleId);
    expect(details, isNotNull);
    expect(details!.payments, hasLength(1));
    expect(details.payments.single.transactionReference, reference);
    expect(details.payments.single.saleId, saleId);
  });

  test('preserved through a real backup -> restore round trip', () async {
    final first = await sellWithReference(db);
    final firstSaleId = first.sale.id;

    final platform = createBackupPlatform();
    final authz = AuthorizationService(AuthDao(db));
    final backupService = BackupService(
      db: db,
      authz: authz,
      auditDao: AuditDao(db),
      platform: platform,
      configStore: BackupConfigStore(
        platform: platform,
        documentsPath: () async => tempRoot.path,
      ),
    );
    final backup = await backupService.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );

    // The backup FILE itself carries the reference (raw read).
    final rawBackup = sql.sqlite3.open(
      backup.path,
      mode: sql.OpenMode.readOnly,
    );
    try {
      final rows = rawBackup.select(
        'SELECT transaction_reference FROM payments',
      );
      expect(rows, hasLength(1));
      expect(rows.single['transaction_reference'], reference);
    } finally {
      rawBackup.dispose();
    }

    // Diverge the live database AFTER the backup: a second sale with
    // a different reference. A correct restore must bring back the
    // backup's dataset — first sale + its reference, second sale gone.
    final second = await sellWithReference(db, ref: 'AFTER-BACKUP');
    expect(second.sale.id, isNot(firstSaleId));

    final restoreService = RestoreService(
      backupService: backupService,
      platform: platform,
      authz: authz,
      auditDao: AuditDao(db),
      reloader: reloader,
      databaseDirectory: () async => tempRoot.path,
      databaseFileName: 'pharmacy_offline_v2.sqlite',
    );
    await restoreService.restoreBackup(
      actorId: adminId,
      backupFileName: backup.fileName,
    );

    final restoredDb = reloader.current;
    final restoredSaleDao = SaleDao(restoredDb);
    final restoredFirst = await restoredSaleDao.getById(firstSaleId);
    expect(restoredFirst, isNotNull);
    expect(
      restoredFirst!.payments.single.transactionReference,
      reference,
    );
    expect(await restoredSaleDao.getById(second.sale.id), isNull);
  });

  test(
    'payments without a reference (older records / cash) store NULL',
    () async {
      // A sale whose payment input carries no reference — the shape
      // of every payment recorded before C-7 — persists NULL, and a
      // bank transfer without a reference behaves the same.
      final cashResult = await saleService.createSale(
        pharmacyId: pharmacyId,
        salesPin: SalesPinTestHelper.defaultPin,
        items: [
          SaleCartItemInput(
            medicineId: medicineId,
            medicineName: 'Paracetamol 500mg',
            quantity: 1,
            unitPrice: 100,
          ),
        ],
        payment: const SalePaymentInput(method: PaymentMethod.cash, amount: 100),
      );
      final noRefTransfer = await sellWithReference(db, ref: null);

      final payments = await db.select(db.payments).get();
      expect(payments, hasLength(2));
      final bySale = {for (final p in payments) p.saleId: p};
      expect(bySale[cashResult.sale.id]!.transactionReference, isNull);
      expect(bySale[noRefTransfer.sale.id]!.transactionReference, isNull);
    },
  );
}
