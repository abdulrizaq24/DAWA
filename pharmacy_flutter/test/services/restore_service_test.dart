import 'dart:async';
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
import 'package:pharmacy_flutter/services/backup_platform_api.dart';
import 'package:pharmacy_flutter/services/backup_service.dart';
import 'package:pharmacy_flutter/services/restore_recovery.dart';
import 'package:pharmacy_flutter/services/restore_service.dart';
import 'package:sqlite3/sqlite3.dart';

/// Milestone C-2: database restore.
///
/// Same discipline as the C-1 backup tests: real file-backed
/// databases in fresh system-temp directories, opened with the
/// production WAL setup. The canonical database lives directly in the
/// temp root, the backup folder is `<root>/backups`, and tearDown
/// deletes the whole tree — nothing can touch a real documents
/// directory.
void _walSetup(Database rawDb) {
  rawDb.execute('PRAGMA journal_mode = WAL;');
  rawDb.execute('PRAGMA foreign_keys = ON;');
  rawDb.execute('PRAGMA synchronous = NORMAL;');
}

/// Delegating platform with fault/delay hooks, used to force the
/// exact failure points the rollback design has to survive.
class FaultPlatform implements BackupPlatform {
  final BackupPlatform _inner;

  FaultPlatform(this._inner);

  /// Return true to make a rename throw a [FileSystemException].
  bool Function(String from, String to)? renameFault;

  /// Awaited before a rename is performed (delay injection).
  Future<void> Function(String from, String to)? beforeRename;

  /// Awaited after a rename succeeded (e.g. corrupting the placed
  /// file to force a post-restore verification failure).
  Future<void> Function(String from, String to)? afterRename;

  /// Awaited after a copy succeeded (delay injection).
  Future<void> Function(String from, String to)? afterCopy;

  @override
  bool get isSupported => _inner.isSupported;

  @override
  Future<String> applicationDocumentsPath() =>
      _inner.applicationDocumentsPath();

  @override
  Future<bool> directoryExists(String p) => _inner.directoryExists(p);

  @override
  Future<void> createDirectory(String p) => _inner.createDirectory(p);

  @override
  Future<bool> fileExists(String p) => _inner.fileExists(p);

  @override
  Future<void> deleteFile(String p) => _inner.deleteFile(p);

  @override
  Future<void> renameFile(String from, String to) async {
    if (renameFault?.call(from, to) ?? false) {
      throw FileSystemException('injected rename failure', from);
    }
    await beforeRename?.call(from, to);
    await _inner.renameFile(from, to);
    await afterRename?.call(from, to);
  }

  @override
  Future<void> copyFile(String from, String to) async {
    await _inner.copyFile(from, to);
    await afterCopy?.call(from, to);
  }

  @override
  Future<int> fileSize(String p) => _inner.fileSize(p);

  @override
  Future<List<BackupFileEntry>> listFiles(
    String dirPath,
    bool Function(String name) matches,
  ) => _inner.listFiles(dirPath, matches);

  @override
  Future<String?> readTextFile(String p) => _inner.readTextFile(p);

  @override
  Future<void> writeTextFile(String p, String contents) =>
      _inner.writeTextFile(p, contents);

  @override
  Future<BackupValidationResult> validateDatabaseFile(
    String p, {
    required int expectedUserVersion,
    required Set<String> expectedTables,
  }) => _inner.validateDatabaseFile(
    p,
    expectedUserVersion: expectedUserVersion,
    expectedTables: expectedTables,
  );

  @override
  Future<int?> countTableRows(String p, String table) =>
      _inner.countTableRows(p, table);
}

/// Test [DatabaseReloader]: closes and reopens a real file-backed
/// database over the canonical temp path, with the production WAL
/// setup. Tracks its closed state so rollback's best-effort second
/// close is a no-op instead of a double close.
class TestReloader implements DatabaseReloader {
  final String dbPath;
  AppDatabase current;
  bool _closed = false;

  TestReloader(this.current, this.dbPath);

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

void main() {
  late Directory tempRoot;
  late String backupDir;
  late String dbFilePath;
  late String markerPath;
  late AppDatabase db;
  late AuthDao authDao;
  late FaultPlatform platform;
  late BackupService backupService;
  late TestReloader reloader;
  late RestoreService restoreService;
  late DateTime clockNow;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  late String adminRoleId;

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

  Future<List<String>> usernames(AppDatabase d) async =>
      (await d.select(d.users).get()).map((u) => u.username).toList();

  Future<void> insertUser(
    String id,
    String username, {
    bool active = true,
  }) async {
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(adminRoleId),
        name: drift.Value(username),
        username: drift.Value(username),
        passwordHash: const drift.Value('hash'),
        isActive: drift.Value(active),
      ),
    );
  }

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp(
      'pharmacare-restore-test-',
    );
    backupDir = path.join(tempRoot.path, 'backups');
    dbFilePath = path.join(tempRoot.path, 'pharmacy_offline_v2.sqlite');
    markerPath = path.join(tempRoot.path, 'restore_in_progress.json');
    clockNow = DateTime(2026, 11, 12, 10, 0, 0);
    db = AppDatabase(NativeDatabase(File(dbFilePath), setup: _walSetup));
    authDao = AuthDao(db);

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
    adminRoleId = adminRole.id;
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

    platform = FaultPlatform(createBackupPlatform());
    final configStore = BackupConfigStore(
      platform: platform,
      documentsPath: () async => tempRoot.path,
    );
    final authz = AuthorizationService(authDao);
    backupService = BackupService(
      db: db,
      authz: authz,
      auditDao: AuditDao(db),
      platform: platform,
      configStore: configStore,
      clock: () => clockNow,
    );
    reloader = TestReloader(db, dbFilePath);
    restoreService = RestoreService(
      backupService: backupService,
      platform: platform,
      authz: authz,
      auditDao: AuditDao(db),
      reloader: reloader,
      databaseDirectory: () async => tempRoot.path,
      databaseFileName: 'pharmacy_offline_v2.sqlite',
      clock: () => clockNow,
    );
  });

  tearDown(() async {
    try {
      await reloader.current.close();
    } on Object {
      // Already closed by a restore path; nothing to do.
    }
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  /// Data set A is the seed (admin + pharmacist). This adds a third
  /// user, turning the live database into data set B.
  Future<void> mutateToDataSetB() => insertUser(UuidGenerator.v4(), 'extra');

  test(
    'happy path: restore replaces data set B with the backed-up '
    'data set A, with a verified safety backup and full audit trail',
    () async {
      final b1 = await backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );
      clockNow = clockNow.add(const Duration(minutes: 5));
      await mutateToDataSetB();
      expect(
        await usernames(db),
        containsAll(['admin', 'pharmacist', 'extra']),
      );

      final result = await restoreService.restoreBackup(
        actorId: adminId,
        backupFileName: b1.fileName,
      );

      expect(result.restoredFromFile, b1.fileName);
      expect(result.safetyBackupFile, isNot(b1.fileName));

      // The safety backup exists, is valid, and — because the
      // restore_started audit is written before the safety snapshot —
      // it contains the record of the restore attempt.
      final safetyPath = path.join(backupDir, result.safetyBackupFile);
      expect(await File(safetyPath).exists(), isTrue);
      final safetyValidation = await backupService.validateBackupFile(
        safetyPath,
      );
      expect(safetyValidation.valid, isTrue);
      final safetyRaw = sqlite3.open(safetyPath, mode: OpenMode.readOnly);
      try {
        final actions = safetyRaw
            .select('SELECT action FROM audit_logs')
            .map((r) => r['action'] as String)
            .toList();
        expect(actions, contains('database.restore_started'));
      } finally {
        safetyRaw.dispose();
      }

      // The reopened database is data set A again.
      final restored = reloader.current;
      expect(await usernames(restored), containsAll(['admin', 'pharmacist']));
      expect(await usernames(restored), hasLength(2));

      // restore_completed landed in the RESTORED database, scoped to
      // the restored pharmacy, attributed to the restoring admin.
      final audits = await restored.select(restored.auditLogs).get();
      final completed = audits.where(
        (a) => a.action == 'database.restore_completed',
      );
      expect(completed, hasLength(1));
      expect(completed.single.actorId, adminId);
      expect(completed.single.pharmacyId, pharmacyId);
      expect(completed.single.entityType, 'database_backup');
      final payload =
          jsonDecode(completed.single.newValues!) as Map<String, dynamic>;
      expect(payload['restoredFrom'], b1.fileName);
      expect(payload['safetyBackup'], result.safetyBackupFile);

      // Marker is gone and the pre-restore set is kept as a second
      // safety net.
      expect(await File(markerPath).exists(), isFalse);
      final keptAside = tempRoot
          .listSync()
          .whereType<File>()
          .where((f) => path.basename(f.path).contains('.pre-restore-'))
          .toList();
      expect(keptAside, isNotEmpty);
    },
  );

  test('WAL data written before the backup survives the round trip and '
      'no swap debris is left behind', () async {
    // Seed rows are committed through Drift in WAL mode and the
    // database is deliberately left open: the -wal companion holds
    // data a naive file copy of the main file would lose.
    expect(await File('$dbFilePath-wal').exists(), isTrue);

    final b1 = await backupService.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    await mutateToDataSetB();

    await restoreService.restoreBackup(
      actorId: adminId,
      backupFileName: b1.fileName,
    );

    final restored = reloader.current;
    expect(await usernames(restored), containsAll(['admin', 'pharmacist']));
    expect(await usernames(restored), hasLength(2));
    expect(
      (await restored.select(restored.pharmacies).get()).single.name,
      'Apotek Sehat',
    );
    expect(await File(dbFilePath).exists(), isTrue);
    expect(await File('$dbFilePath.restore-tmp').exists(), isFalse);
    expect(await File(markerPath).exists(), isFalse);
  });

  test('corrupted candidate is rejected at validation; the live '
      'database is untouched and no safety backup is created', () async {
    final b1 = await backupService.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    final file = File(b1.path);
    final bytes = await file.readAsBytes();
    await file.writeAsBytes(bytes.sublist(0, bytes.length ~/ 3));
    final filesBefore = await backupFiles();

    await expectLater(
      restoreService.restoreBackup(
        actorId: adminId,
        backupFileName: b1.fileName,
      ),
      throwsA(
        isA<RestoreException>().having((e) => e.stage, 'stage', 'validation'),
      ),
    );

    expect(await backupFiles(), hasLength(filesBefore.length));
    expect(await File(markerPath).exists(), isFalse);
    // The live database never closed and still serves data set A.
    expect(await usernames(db), hasLength(2));
  });

  group('candidate rejection', () {
    test('incompatible schema version is rejected', () async {
      final crafted = File(path.join(backupDir, 'wrong-version.sqlite'));
      await Directory(backupDir).create(recursive: true);
      final raw = sqlite3.open(crafted.path);
      raw.execute('CREATE TABLE pharmacies (id TEXT PRIMARY KEY)');
      // Features C + D consequence: version 5 is now
      // CURRENT, so the "incompatible version" fixture uses a future
      // version (6) — neither current (5) nor migratable (4).
      raw.execute('PRAGMA user_version = 6');
      raw.dispose();

      await expectLater(
        restoreService.restoreBackup(
          actorId: adminId,
          backupFileName: 'wrong-version.sqlite',
        ),
        throwsA(
          isA<RestoreException>().having((e) => e.stage, 'stage', 'validation'),
        ),
      );
      expect(await usernames(db), hasLength(2));
    });

    test('a backup missing a required table is rejected', () async {
      final b1 = await backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );
      final brokenPath = path.join(backupDir, 'missing-table.sqlite');
      await File(b1.path).copy(brokenPath);
      final raw = sqlite3.open(brokenPath);
      raw.execute('DROP TABLE payments');
      raw.dispose();

      await expectLater(
        restoreService.restoreBackup(
          actorId: adminId,
          backupFileName: 'missing-table.sqlite',
        ),
        throwsA(
          isA<RestoreException>().having((e) => e.stage, 'stage', 'validation'),
        ),
      );
      expect(await usernames(db), hasLength(2));
    });

    test('the active database cannot be its own restore source', () async {
      // Point the backup folder AT the documents folder so the
      // canonical name resolves inside it.
      final store = BackupConfigStore(
        platform: platform,
        documentsPath: () async => tempRoot.path,
      );
      await store.save(BackupConfig(directoryPath: tempRoot.path));
      final selfService = RestoreService(
        backupService: BackupService(
          db: db,
          authz: AuthorizationService(authDao),
          auditDao: AuditDao(db),
          platform: platform,
          configStore: store,
          clock: () => clockNow,
        ),
        platform: platform,
        authz: AuthorizationService(authDao),
        auditDao: AuditDao(db),
        reloader: reloader,
        databaseDirectory: () async => tempRoot.path,
        databaseFileName: 'pharmacy_offline_v2.sqlite',
        clock: () => clockNow,
      );

      await expectLater(
        selfService.restoreBackup(
          actorId: adminId,
          backupFileName: 'pharmacy_offline_v2.sqlite',
        ),
        throwsA(
          isA<RestoreException>().having((e) => e.stage, 'stage', 'candidate'),
        ),
      );
    });

    test('nonexistent files and non-sqlite names are rejected', () async {
      await expectLater(
        restoreService.restoreBackup(
          actorId: adminId,
          backupFileName: 'no-such-backup.sqlite',
        ),
        throwsA(
          isA<RestoreException>().having((e) => e.stage, 'stage', 'candidate'),
        ),
      );
      await expectLater(
        restoreService.restoreBackup(
          actorId: adminId,
          backupFileName: 'notes.txt',
        ),
        throwsA(
          isA<RestoreException>().having((e) => e.stage, 'stage', 'candidate'),
        ),
      );
      await expectLater(
        restoreService.restoreBackup(
          actorId: adminId,
          backupFileName: '../pharmacy_offline_v2.sqlite',
        ),
        throwsA(
          isA<RestoreException>().having((e) => e.stage, 'stage', 'candidate'),
        ),
      );
    });
  });

  test('safety-backup failure aborts the restore before the database '
      'is closed or anything is replaced', () async {
    final b1 = await backupService.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    await mutateToDataSetB();
    // From now on, the rename that finalizes a backup fails — the
    // safety backup inside the restore cannot complete.
    platform.renameFault = (from, to) => from.endsWith('.tmp.sqlite');

    await expectLater(
      restoreService.restoreBackup(
        actorId: adminId,
        backupFileName: b1.fileName,
      ),
      throwsA(
        isA<RestoreException>().having(
          (e) => e.stage,
          'stage',
          'safety-backup',
        ),
      ),
    );
    platform.renameFault = null;

    expect(await backupFiles(), hasLength(1));
    expect(await File(markerPath).exists(), isFalse);
    // Never closed, never swapped: data set B is live and intact.
    expect(await usernames(db), hasLength(3));
  });

  test('failure renaming the active database triggers rollback; the '
      'original stays live and the failure is audited', () async {
    final b1 = await backupService.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    await mutateToDataSetB();
    platform.renameFault = (from, to) => to.contains('.pre-restore-');

    await expectLater(
      restoreService.restoreBackup(
        actorId: adminId,
        backupFileName: b1.fileName,
      ),
      throwsA(
        isA<RestoreException>()
            .having((e) => e.stage, 'stage', 'swap')
            .having((e) => e.rollbackSucceeded, 'rollbackSucceeded', isTrue)
            .having((e) => e.safetyBackupFile, 'safetyBackupFile', isNotNull),
      ),
    );
    platform.renameFault = null;

    // The safety backup survived the failed restore.
    expect(await backupFiles(), hasLength(2));
    expect(await File(markerPath).exists(), isFalse);
    // Rollback reopened the ORIGINAL database: data set B intact.
    final reopened = reloader.current;
    expect(await usernames(reopened), hasLength(3));
    // …and the failure was audited into it.
    final audits = await reopened.select(reopened.auditLogs).get();
    final failed = audits.where((a) => a.action == 'database.restore_failed');
    expect(failed, hasLength(1));
    final payload =
        jsonDecode(failed.single.newValues!) as Map<String, dynamic>;
    expect(payload['stage'], 'swap');
    expect(payload['candidate'], b1.fileName);
  });

  test('post-restore verification failure rolls back to the original '
      'database; the safety backup remains', () async {
    final b1 = await backupService.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    await mutateToDataSetB();
    // Corrupt the placed database the moment it lands at the
    // canonical name, so reopen + probe must fail.
    platform.afterRename = (from, to) async {
      if (to == dbFilePath && from.endsWith('.restore-tmp')) {
        final placed = File(to);
        final bytes = await placed.readAsBytes();
        await placed.writeAsBytes(bytes.sublist(0, bytes.length ~/ 2));
      }
    };

    await expectLater(
      restoreService.restoreBackup(
        actorId: adminId,
        backupFileName: b1.fileName,
      ),
      throwsA(
        isA<RestoreException>()
            .having((e) => e.stage, 'stage', 'verification')
            .having((e) => e.rollbackSucceeded, 'rollbackSucceeded', isTrue),
      ),
    );
    platform.afterRename = null;

    expect(await backupFiles(), hasLength(2));
    expect(await File(markerPath).exists(), isFalse);
    final reopened = reloader.current;
    expect(await usernames(reopened), hasLength(3));
    final audits = await reopened.select(reopened.auditLogs).get();
    expect(audits.map((a) => a.action), contains('database.restore_failed'));
  });

  group('crash recovery', () {
    test('marker + missing canonical + pre-restore set recovers the '
        'original file', () async {
      final dir = await Directory.systemTemp.createTemp('pharmacare-recovery-');
      addTearDown(() => dir.delete(recursive: true));
      const name = 'pharmacy_offline_v2.sqlite';
      await File(
        path.join(dir.path, '$name.pre-restore-20260101000000'),
      ).writeAsBytes([1, 2, 3, 4]);
      await File(
        path.join(dir.path, '$name-wal.pre-restore-20260101000000'),
      ).writeAsBytes([5, 6]);
      await File(
        path.join(dir.path, 'restore_in_progress.json'),
      ).writeAsString('{}');

      final recovered = await RestoreRecovery.checkAndRecover(
        platform: createBackupPlatform(),
        databaseDirectory: dir.path,
        databaseFileName: name,
      );

      expect(recovered, isTrue);
      expect(await File(path.join(dir.path, name)).readAsBytes(), [1, 2, 3, 4]);
      expect(await File(path.join(dir.path, '$name-wal')).readAsBytes(), [
        5,
        6,
      ]);
      expect(
        await File(path.join(dir.path, 'restore_in_progress.json')).exists(),
        isFalse,
      );
    });

    test('marker + present canonical only clears the marker', () async {
      final dir = await Directory.systemTemp.createTemp('pharmacare-recovery-');
      addTearDown(() => dir.delete(recursive: true));
      const name = 'pharmacy_offline_v2.sqlite';
      await File(path.join(dir.path, name)).writeAsBytes([7, 7, 7]);
      await File(
        path.join(dir.path, 'restore_in_progress.json'),
      ).writeAsString('{}');

      final recovered = await RestoreRecovery.checkAndRecover(
        platform: createBackupPlatform(),
        databaseDirectory: dir.path,
        databaseFileName: name,
      );

      expect(recovered, isFalse);
      expect(await File(path.join(dir.path, name)).readAsBytes(), [7, 7, 7]);
      expect(
        await File(path.join(dir.path, 'restore_in_progress.json')).exists(),
        isFalse,
      );
    });
  });

  group('concurrency gate', () {
    test('while a restore holds the gate, backups are refused and a '
        'second restore is rejected', () async {
      final b1 = await backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );
      final copyStarted = Completer<void>();
      final releaseCopy = Completer<void>();
      platform.afterCopy = (from, to) async {
        if (!copyStarted.isCompleted) copyStarted.complete();
        await releaseCopy.future;
      };

      final restoreFuture = restoreService.restoreBackup(
        actorId: adminId,
        backupFileName: b1.fileName,
      );
      await copyStarted.future.timeout(const Duration(seconds: 30));

      await expectLater(
        backupService.createBackup(
          actorId: adminId,
          trigger: BackupTrigger.manual,
        ),
        throwsA(isA<BackupException>()),
      );
      await expectLater(
        backupService.runAutomaticBackup(BackupTrigger.interval),
        throwsA(isA<BackupException>()),
      );
      await expectLater(
        restoreService.restoreBackup(
          actorId: adminId,
          backupFileName: b1.fileName,
        ),
        throwsA(
          isA<RestoreException>().having((e) => e.stage, 'stage', 'lock'),
        ),
      );

      releaseCopy.complete();
      final result = await restoreFuture;
      expect(result.restoredFromFile, b1.fileName);
      platform.afterCopy = null;
    });

    test('a backup in flight blocks a restore at the gate', () async {
      // A completed backup first, so the restore attempt has a valid
      // candidate and can only be stopped by the gate.
      final existing = await backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );

      final renameStarted = Completer<void>();
      final releaseRename = Completer<void>();
      platform.beforeRename = (from, to) async {
        if (from.endsWith('.tmp.sqlite')) {
          if (!renameStarted.isCompleted) renameStarted.complete();
          await releaseRename.future;
        }
      };

      final backupFuture = backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );
      await renameStarted.future.timeout(const Duration(seconds: 30));

      await expectLater(
        restoreService.restoreBackup(
          actorId: adminId,
          backupFileName: existing.fileName,
        ),
        throwsA(
          isA<RestoreException>().having((e) => e.stage, 'stage', 'lock'),
        ),
      );

      releaseRename.complete();
      final backup = await backupFuture;
      expect(backup.validation.valid, isTrue);
      platform.beforeRename = null;
    });
  });

  group('schema version compatibility (Phase A)', () {
    test('a backup created now is schema version 5 and restores '
        'through the current-version path', () async {
      final b1 = await backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );
      final raw = sqlite3.open(b1.path, mode: OpenMode.readOnly);
      try {
        expect(raw.select('PRAGMA user_version').single.values.single, 5);
      } finally {
        raw.dispose();
      }
      await mutateToDataSetB();

      final result = await restoreService.restoreBackup(
        actorId: adminId,
        backupFileName: b1.fileName,
      );

      expect(result.restoredFromFile, b1.fileName);
      expect(await usernames(reloader.current), hasLength(2));
    });

    test('a genuine V3 backup is now REJECTED: the one-version-back '
        'window moved to V4 with Schema V5', () async {
      await Directory(backupDir).create(recursive: true);
      final candidatePath = path.join(backupDir, 'legacy-v3.sqlite');
      await File(
        'test/fixtures/pharmacy_v3_fixture.sqlite',
      ).copy(candidatePath);

      await expectLater(
        restoreService.restoreBackup(
          actorId: adminId,
          backupFileName: 'legacy-v3.sqlite',
        ),
        throwsA(
          isA<RestoreException>().having((e) => e.stage, 'stage', 'validation'),
        ),
      );
      // The live database still serves data set A.
      expect(await usernames(db), hasLength(2));
    });

    test('a genuine V4 backup is migrated in isolation and restored '
        'with data intact; the original backup file stays at V4', () async {
      await Directory(backupDir).create(recursive: true);
      final candidatePath = path.join(backupDir, 'legacy-v4.sqlite');
      await File(
        'test/fixtures/pharmacy_v4_fixture.sqlite',
      ).copy(candidatePath);

      final result = await restoreService.restoreBackup(
        actorId: adminId,
        backupFileName: 'legacy-v4.sqlite',
      );

      expect(result.restoredFromFile, 'legacy-v4.sqlite');
      expect(result.safetyBackupFile, isNotNull);

      // The restored database is the fixture's data at V5: the V4
      // pricing data (markup, both override flags and the hand-set
      // prices) preserved verbatim through the additive migration.
      final restored = reloader.current;
      final version = await restored
          .customSelect('PRAGMA user_version')
          .getSingle();
      expect(version.data['user_version'], 5);
      final pharmacies = await restored.select(restored.pharmacies).get();
      expect(pharmacies.single.name, 'Fixture Pharmacy');
      expect(pharmacies.single.markupPercentX100, 3000);
      final medicines = await restored.select(restored.medicines).get();
      expect(medicines, hasLength(2));
      expect(medicines.every((m) => m.sellingPriceIsOverride), isTrue);
      expect(
        medicines.map((m) => m.sellingPrice),
        containsAll([1500, 2999]),
      );
      expect(await restored.select(restored.sales).get(), hasLength(1));
      final audits = await restored.select(restored.auditLogs).get();
      expect(
        audits.map((a) => a.action),
        contains('database.restore_completed'),
      );

      // The ORIGINAL backup file was never modified: still V4,
      // still no V5 PIN columns.
      final raw = sqlite3.open(candidatePath, mode: OpenMode.readOnly);
      try {
        expect(raw.select('PRAGMA user_version').single.values.single, 4);
        final columns = raw
            .select('PRAGMA table_info(pharmacies)')
            .map((r) => r['name'] as String)
            .toList();
        expect(columns, isNot(contains('pin_failed_attempts')));
        expect(columns, contains('markup_percent_x100'));
      } finally {
        raw.dispose();
      }

      // No migration debris in the backup folder, marker cleared.
      final leftovers = Directory(backupDir)
          .listSync()
          .whereType<File>()
          .where((f) => path.basename(f.path).contains('.migrating-'))
          .toList();
      expect(leftovers, isEmpty);
      expect(await File(markerPath).exists(), isFalse);
    });

    test('a fake V4 backup that fails post-migration validation is '
        'rejected at migrateCandidate before any safety backup', () async {
      await Directory(backupDir).create(recursive: true);
      final brokenPath = path.join(backupDir, 'fake-v4.sqlite');
      await File('test/fixtures/pharmacy_v4_fixture.sqlite').copy(brokenPath);
      // The file still CLAIMS schema version 4, but one table is
      // gone, so the migrated copy can never pass validation.
      final raw = sqlite3.open(brokenPath);
      raw.execute('DROP TABLE payments');
      raw.dispose();

      final filesBefore = await backupFiles();
      await expectLater(
        restoreService.restoreBackup(
          actorId: adminId,
          backupFileName: 'fake-v4.sqlite',
        ),
        throwsA(
          isA<RestoreException>().having(
            (e) => e.stage,
            'stage',
            'migrateCandidate',
          ),
        ),
      );

      // Nothing consumed, nothing touched: the live database still
      // serves data set A, no safety backup was created, no marker
      // or migration debris remains.
      expect(await usernames(db), hasLength(2));
      expect(await backupFiles(), hasLength(filesBefore.length));
      expect(await File(markerPath).exists(), isFalse);
      final leftovers = Directory(backupDir)
          .listSync()
          .whereType<File>()
          .where((f) => path.basename(f.path).contains('.migrating-'))
          .toList();
      expect(leftovers, isEmpty);
    });
  });

  test('pharmacist, unknown and inactive actors are rejected before '
      'anything is touched', () async {
    final b1 = await backupService.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );

    await expectLater(
      restoreService.restoreBackup(
        actorId: pharmacistId,
        backupFileName: b1.fileName,
      ),
      throwsA(isA<AuthorizationException>()),
    );
    await expectLater(
      restoreService.restoreBackup(
        actorId: 'no-such-user',
        backupFileName: b1.fileName,
      ),
      throwsA(isA<AuthorizationException>()),
    );

    final inactiveAdminId = UuidGenerator.v4();
    await insertUser(inactiveAdminId, 'inactive-admin', active: false);
    await expectLater(
      restoreService.restoreBackup(
        actorId: inactiveAdminId,
        backupFileName: b1.fileName,
      ),
      throwsA(isA<AuthorizationException>()),
    );

    // No safety backup was created and the live database is intact.
    expect(await backupFiles(), hasLength(1));
    expect(await File(markerPath).exists(), isFalse);
    expect(await usernames(db), hasLength(3));
  });
}
