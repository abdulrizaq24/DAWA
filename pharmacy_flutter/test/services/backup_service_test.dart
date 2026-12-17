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
import 'package:pharmacy_flutter/services/backup_scheduler.dart';
import 'package:pharmacy_flutter/services/backup_service.dart';
import 'package:sqlite3/sqlite3.dart';

/// Milestone C-1: database backup.
///
/// Every test runs against a REAL file-backed database in a fresh
/// system-temp directory, opened with the same WAL setup as
/// production (connection_io.dart). Nothing here can touch a real
/// documents directory: the config store's documents path is injected
/// to the temp root, and tearDown deletes the whole tree.
void main() {
  late Directory tempRoot;
  late String backupDir;
  late String dbFilePath;
  late AppDatabase db;
  late AuthDao authDao;
  late BackupConfigStore configStore;
  late BackupService service;
  late DateTime clockNow;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();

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
    tempRoot = await Directory.systemTemp.createTemp('pharmacare-backup-test-');
    backupDir = path.join(tempRoot.path, 'backups');
    clockNow = DateTime(2026, 11, 12, 10, 0, 0);
    dbFilePath = path.join(tempRoot.path, 'pharmacy_offline_v2.sqlite');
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

    final platform = createBackupPlatform();
    configStore = BackupConfigStore(
      platform: platform,
      documentsPath: () async => tempRoot.path,
    );
    service = BackupService(
      db: db,
      authz: AuthorizationService(authDao),
      auditDao: AuditDao(db),
      platform: platform,
      configStore: configStore,
      clock: () => clockNow,
    );
  });

  tearDown(() async {
    await db.close();
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test('manual backup by admin is a valid standalone database and '
      'includes data still living in the WAL', () async {
    // The seed data was written through Drift in WAL mode and the
    // database is deliberately NOT closed or checkpointed: a -wal
    // companion exists and holds committed rows a naive file copy
    // of the main .sqlite would lose.
    expect(await File('$dbFilePath-wal').exists(), isTrue);

    final result = await service.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );

    expect(result.fileName, startsWith('pharmacare-backup-'));
    expect(await File(result.path).exists(), isTrue);
    expect(await File('${result.path}.json').exists(), isTrue);
    expect(result.validation.valid, isTrue);

    // Standalone open, completely outside Drift.
    final check = sqlite3.open(result.path, mode: OpenMode.readOnly);
    try {
      expect(check.select('PRAGMA integrity_check').single.values.single, 'ok');
      // Features C + D consequence: the current schema version
      // is 5.
      expect(check.select('PRAGMA user_version').single.values.single, 5);
      final tables = check
          .select(
            "SELECT name FROM sqlite_master WHERE type = 'table' "
            "AND name NOT LIKE 'sqlite_%'",
          )
          .map((r) => r['name'] as String)
          .toSet();
      expect(tables, BackupService.expectedTables);
      expect(check.select('SELECT COUNT(*) AS c FROM users').single['c'], 2);
      expect(
        check.select('SELECT name FROM pharmacies').single['name'],
        'Apotek Sehat',
      );
    } finally {
      check.dispose();
    }

    // And it reopens as an independent Drift database.
    final reopened = AppDatabase(NativeDatabase(File(result.path)));
    try {
      final users = await reopened.select(reopened.users).get();
      expect(users, hasLength(2));
    } finally {
      await reopened.close();
    }
  });

  test('backups are created at schema version 5 (Features C + D): '
      'the file validates against the current version and '
      'the sidecar says 5', () async {
    final result = await service.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );

    final check = sqlite3.open(result.path, mode: OpenMode.readOnly);
    try {
      expect(check.select('PRAGMA user_version').single.values.single, 5);
      // The V3 patients column is present in new backups.
      final columns = check
          .select('PRAGMA table_info(patients)')
          .map((r) => r['name'] as String)
          .toList();
      expect(columns, contains('is_active'));
      // The V4 pricing columns are present in new backups.
      final pharmacyColumns = check
          .select('PRAGMA table_info(pharmacies)')
          .map((r) => r['name'] as String)
          .toList();
      expect(pharmacyColumns, contains('markup_percent_x100'));
      final medicineColumns = check
          .select('PRAGMA table_info(medicines)')
          .map((r) => r['name'] as String)
          .toList();
      expect(medicineColumns, contains('selling_price_is_override'));
      // The V5 profile/PIN columns are present in new backups.
      expect(pharmacyColumns, contains('pin_failed_attempts'));
      expect(pharmacyColumns, contains('pin_locked_until'));
      final userColumns = check
          .select('PRAGMA table_info(users)')
          .map((r) => r['name'] as String)
          .toList();
      expect(userColumns, contains('avatar_path'));
      expect(userColumns, contains('sales_pin_hash'));
    } finally {
      check.dispose();
    }

    final sidecar =
        jsonDecode(await File('${result.path}.json').readAsString())
            as Map<String, dynamic>;
    expect(sidecar['userVersion'], 5);

    final validation = await service.validateBackupFile(result.path);
    expect(validation.valid, isTrue);
    expect(validation.userVersion, 5);
  });

  test(
    'backup does not modify the active database (audit row aside)',
    () async {
      Future<Map<String, int>> counts() async => {
        'users': (await db.select(db.users).get()).length,
        'pharmacies': (await db.select(db.pharmacies).get()).length,
        'roles': (await db.select(db.roles).get()).length,
      };

      final before = await counts();
      await service.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );
      expect(await counts(), before);

      // The one intended write into the active DB: the audit trail entry.
      final audits = await db.select(db.auditLogs).get();
      expect(audits, hasLength(1));
      expect(audits.single.action, 'database.backup_created');
      expect(audits.single.actorId, adminId);
      expect(audits.single.entityType, 'database_backup');
    },
  );

  test('pharmacist is rejected for backup, settings and history', () async {
    await expectLater(
      service.createBackup(
        actorId: pharmacistId,
        trigger: BackupTrigger.manual,
      ),
      throwsA(isA<AuthorizationException>()),
    );
    await expectLater(
      service.updateConfig(
        pharmacistId,
        BackupConfig(directoryPath: backupDir),
      ),
      throwsA(isA<AuthorizationException>()),
    );
    await expectLater(
      service.listHistory(actorId: pharmacistId),
      throwsA(isA<AuthorizationException>()),
    );
    expect(await backupFiles(), isEmpty);
  });

  test('overlapping backup requests coalesce into a single backup', () async {
    final first = service.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    final second = service.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    final results = await Future.wait([first, second]);
    expect(results[0].fileName, results[1].fileName);
    expect(results[0].path, results[1].path);
    expect(await backupFiles(), hasLength(1));
  });

  test(
    'retention keeps the newest N backups and never the unrelated files',
    () async {
      await service.updateConfig(
        adminId,
        BackupConfig(
          directoryPath: backupDir,
          retentionCount: 10,
          autoIntervalHours: 24,
          autoEnabled: true,
        ),
      );
      final dir = Directory(backupDir);
      final baseMs = DateTime(2026, 1, 1).millisecondsSinceEpoch;
      for (var i = 1; i <= 12; i++) {
        final name =
            'pharmacare-backup-20260101-${i.toString().padLeft(6, '0')}.sqlite';
        await File(path.join(backupDir, name)).writeAsBytes([1, 2, 3]);
        await File(path.join(backupDir, '$name.json')).writeAsString(
          jsonEncode({
            'fileName': name,
            'createdAt': baseMs + i * 60000,
            'sizeBytes': 3,
            'trigger': 'manual',
            'actorId': adminId,
            'integrity': 'ok',
            'userVersion': 3,
          }),
        );
      }
      await File(path.join(backupDir, 'notes.txt')).writeAsString('keep me');
      await File(path.join(backupDir, 'other.sqlite')).writeAsBytes([9, 9, 9]);
      expect(await dir.exists(), isTrue);

      clockNow = DateTime(2026, 11, 12, 12, 0, 0);
      final result = await service.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );

      final files = await backupFiles();
      expect(files, hasLength(10));
      final names = files.map((f) => path.basename(f.path)).toSet();
      expect(names, contains(result.fileName));
      // The three oldest fakes (and their sidecars) are pruned.
      for (var i = 1; i <= 3; i++) {
        final name =
            'pharmacare-backup-20260101-${i.toString().padLeft(6, '0')}.sqlite';
        expect(names, isNot(contains(name)));
        expect(
          await File(path.join(backupDir, '$name.json')).exists(),
          isFalse,
        );
      }
      expect(await File(path.join(backupDir, 'notes.txt')).exists(), isTrue);
      expect(await File(path.join(backupDir, 'other.sqlite')).exists(), isTrue);
    },
  );

  test('filesystem failure throws BackupException, leaves no partial '
      'artifacts and keeps the active database intact', () async {
    final blocker = File(path.join(tempRoot.path, 'blocker'));
    await blocker.writeAsString('i am a file, not a folder');
    final badDir = path.join(blocker.path, 'backups');

    // Settings validation rejects the impossible folder up front…
    await expectLater(
      service.updateConfig(adminId, BackupConfig(directoryPath: badDir)),
      throwsA(isA<BackupException>()),
    );

    // …and a config that lands there anyway (e.g. the folder was
    // replaced by a file after saving) fails the backup safely.
    await configStore.save(
      BackupConfig(
        directoryPath: badDir,
        retentionCount: 10,
        autoIntervalHours: 24,
        autoEnabled: true,
      ),
    );
    await expectLater(
      service.createBackup(actorId: adminId, trigger: BackupTrigger.manual),
      throwsA(isA<BackupException>()),
    );
    expect(await backupFiles(), isEmpty);
    expect((await db.select(db.users).get()), hasLength(2));
  });

  test('validation reports a corrupted backup instead of crashing', () async {
    final result = await service.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    final file = File(result.path);
    final bytes = await file.readAsBytes();
    await file.writeAsBytes(bytes.sublist(0, bytes.length ~/ 3));

    final validation = await service.validateBackupFile(result.path);
    expect(validation.valid, isFalse);

    final garbage = File(path.join(backupDir, 'garbage.sqlite'));
    await garbage.writeAsString('this is not a database at all');
    final garbageValidation = await service.validateBackupFile(garbage.path);
    expect(garbageValidation.valid, isFalse);
  });

  test('history lists backups newest-first with recorded metadata', () async {
    final first = await service.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    clockNow = clockNow.add(const Duration(hours: 1));
    final second = await service.createBackup(
      actorId: adminId,
      trigger: BackupTrigger.manual,
    );
    expect(second.fileName, isNot(first.fileName));

    final history = await service.listHistory(actorId: adminId);
    expect(history, hasLength(2));
    expect(history.first.fileName, second.fileName);
    expect(history.last.fileName, first.fileName);
    for (final entry in history) {
      expect(entry.sizeBytes, greaterThan(0));
      expect(entry.integrity, 'ok');
      expect(entry.trigger, BackupTrigger.manual);
      expect(entry.actorId, adminId);
    }
  });

  group('automatic scheduling', () {
    test('isBackupDue truth table', () {
      final now = DateTime(2026, 11, 12, 12, 0, 0);
      const interval = Duration(hours: 24);
      expect(
        isBackupDue(
          lastBackupAt: null,
          now: now,
          interval: interval,
          enabled: false,
        ),
        isFalse,
      );
      expect(
        isBackupDue(
          lastBackupAt: null,
          now: now,
          interval: interval,
          enabled: true,
        ),
        isTrue,
      );
      expect(
        isBackupDue(
          lastBackupAt: now.subtract(const Duration(hours: 1)),
          now: now,
          interval: interval,
          enabled: true,
        ),
        isFalse,
      );
      expect(
        isBackupDue(
          lastBackupAt: now.subtract(const Duration(hours: 25)),
          now: now,
          interval: interval,
          enabled: true,
        ),
        isTrue,
      );
    });

    test('startup check backs up when no backup exists yet', () async {
      final scheduler = BackupScheduler(
        service,
        tickInterval: const Duration(days: 365),
      );
      addTearDown(scheduler.dispose);
      await scheduler.start();

      final files = await backupFiles();
      expect(files, hasLength(1));
      final sidecar =
          jsonDecode(await File('${files.single.path}.json').readAsString())
              as Map<String, dynamic>;
      expect(sidecar['trigger'], 'startup');
      expect(sidecar['actorId'], isNull);
      expect(sidecar['integrity'], 'ok');
    });

    test(
      'startup check does nothing when the newest backup is fresh',
      () async {
        clockNow = DateTime.now();
        await service.createBackup(
          actorId: adminId,
          trigger: BackupTrigger.manual,
        );
        final scheduler = BackupScheduler(service);
        addTearDown(scheduler.dispose);
        await scheduler.runStartupCheck();
        expect(await backupFiles(), hasLength(1));
      },
    );

    test('startup check backs up when the newest backup is overdue', () async {
      final dir = Directory(backupDir);
      await dir.create(recursive: true);
      const name = 'pharmacare-backup-20260101-000001.sqlite';
      await File(path.join(backupDir, name)).writeAsBytes([1, 2, 3]);
      await File(path.join(backupDir, '$name.json')).writeAsString(
        jsonEncode({
          'fileName': name,
          'createdAt': DateTime.now()
              .subtract(const Duration(hours: 72))
              .millisecondsSinceEpoch,
          'sizeBytes': 3,
          'trigger': 'manual',
          'actorId': adminId,
          'integrity': 'ok',
          'userVersion': 3,
        }),
      );
      final scheduler = BackupScheduler(service);
      addTearDown(scheduler.dispose);
      await scheduler.runStartupCheck();
      // The stale fake plus one real fresh backup.
      expect(await backupFiles(), hasLength(2));
    });
  });

  group('config store', () {
    test('round-trips settings; corrupt JSON falls back to defaults', () async {
      final platform = createBackupPlatform();
      BackupConfigStore freshStore() => BackupConfigStore(
        platform: platform,
        documentsPath: () async => tempRoot.path,
      );

      final defaults = await freshStore().load();
      expect(defaults.directoryPath, backupDir);
      expect(defaults.retentionCount, 10);
      expect(defaults.autoIntervalHours, 24);
      expect(defaults.autoEnabled, isTrue);

      await freshStore().save(
        const BackupConfig(
          directoryPath: '/somewhere/else',
          retentionCount: 3,
          autoIntervalHours: 6,
          autoEnabled: false,
        ),
      );
      final loaded = await freshStore().load();
      expect(loaded.directoryPath, '/somewhere/else');
      expect(loaded.retentionCount, 3);
      expect(loaded.autoIntervalHours, 6);
      expect(loaded.autoEnabled, isFalse);

      await File(
        path.join(tempRoot.path, 'backup_config.json'),
      ).writeAsString('{not json');
      final recovered = await freshStore().load();
      expect(recovered.directoryPath, backupDir);
      expect(recovered.retentionCount, 10);
    });
  });
}
