import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as path;
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/backup_platform.dart';
import 'package:pharmacy_flutter/services/backup_service.dart';
import 'package:pharmacy_flutter/services/restore_service.dart';
import 'package:pharmacy_flutter/ui/backups/backups_page.dart';
import 'package:sqlite3/sqlite3.dart';

/// C-5.12 Backups visual redesign coverage: the emerald header,
/// the C-5.10-style tinted settings panel, the history container
/// card, and the reference history rows — all driven against the
/// REAL [BackupService] / [RestoreService] over a file-backed
/// database in a fresh system-temp directory (the C-1/C-2 service
/// harness discipline). Nothing here can touch a real documents
/// directory, and the restore test runs the page's actual confirm
/// dialog against the isolated temp database only.
///
/// The honesty invariant is pinned explicitly: a backup file
/// WITHOUT its creation-time sidecar lists as 'Unverified', never
/// 'Verified' — listing does not re-validate.
///
/// Harness note: any real dart:io / service work done directly in
/// a test body is wrapped in tester.runAsync — a fresh IO future
/// awaited in the fake-async widget-test zone never completes
/// (its completion is posted to an event queue nothing pumps).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void _walSetup(Database rawDb) {
  rawDb.execute('PRAGMA journal_mode = WAL;');
  rawDb.execute('PRAGMA foreign_keys = ON;');
  rawDb.execute('PRAGMA synchronous = NORMAL;');
}

/// Test [DatabaseReloader]: closes and reopens a real file-backed
/// database over the canonical temp path (restore_service_test).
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
  late AppDatabase db;
  late AuthDao authDao;
  late BackupService backupService;
  late TestReloader reloader;
  late RestoreService restoreService;
  late DateTime clockNow;

  late User adminUser;
  late Pharmacy pharmacyRow;
  late String adminRoleId;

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

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp(
      'pharmacare-backups-ui-test-',
    );
    backupDir = path.join(tempRoot.path, 'backups');
    dbFilePath = path.join(tempRoot.path, 'pharmacy_offline_v2.sqlite');
    clockNow = DateTime(2026, 11, 12, 10, 0, 0);
    db = AppDatabase(NativeDatabase(File(dbFilePath), setup: _walSetup));
    authDao = AuthDao(db);

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Apotek Sehat'),
        timezone: const drift.Value('Africa/Khartoum'),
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
    adminUser = await (db.select(
      db.users,
    )..where((t) => t.id.equals(adminId))).getSingle();
    pharmacyRow = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacyRow);

    final platform = createBackupPlatform();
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

    await backupService.updateConfig(
      adminId,
      BackupConfig(
        directoryPath: backupDir,
        retentionCount: 10,
        autoIntervalHours: 24,
        autoEnabled: true,
      ),
    );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    try {
      await reloader.current.close();
    } on Object {
      // Already closed by a restore path; nothing to do.
    }
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
    Locale locale = const Locale('en'),
    bool useRouter = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final overrides = [
      databaseProvider.overrideWithValue(db),
      authStateProvider.overrideWith(
        (ref) => FixedAuthNotifier(
          ref,
          AuthState(currentUser: adminUser, currentPharmacy: pharmacyRow),
        ),
      ),
      backupServiceProvider.overrideWithValue(backupService),
      restoreServiceProvider.overrideWithValue(restoreService),
    ];
    const delegates = [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ];
    if (useRouter) {
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const BackupsPage()),
          GoRoute(
            path: '/login',
            builder: (_, _) =>
                const Scaffold(body: Center(child: Text('Login Screen'))),
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: overrides,
          child: MaterialApp.router(
            locale: locale,
            supportedLocales: const [Locale('en'), Locale('ar')],
            localizationsDelegates: delegates,
            routerConfig: router,
          ),
        ),
      );
    } else {
      await tester.pumpWidget(
        ProviderScope(
          overrides: overrides,
          child: MaterialApp(
            locale: locale,
            supportedLocales: const [Locale('en'), Locale('ar')],
            localizationsDelegates: delegates,
            home: const BackupsPage(),
          ),
        ),
      );
    }
    await settle(tester);
  }

  testWidgets('settings card renders the tinted panel with the seeded config '
      'and Save persists an edited retention count', (tester) async {
    await pumpPage(tester);

    // Header + settings panel composition.
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    expect(find.text('Backups'), findsOneWidget);
    expect(find.text('Manual and automatic database backups'), findsOneWidget);
    expect(find.text('Back Up Now'), findsOneWidget);
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    expect(find.text('Backup Settings'), findsOneWidget);
    expect(
      find.textContaining(
        'Automatic backups run only while the application is open',
      ),
      findsOneWidget,
    );

    // Seeded configuration is loaded into the form.
    final directoryField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Backup folder'),
    );
    expect(directoryField.controller!.text, backupDir);
    final retentionField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Backups to keep'),
    );
    expect(retentionField.controller!.text, '10');
    final intervalField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Backup interval (hours)'),
    );
    expect(intervalField.controller!.text, '24');
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

    // Edit retention and save through the UI.
    await tester.enterText(
      find.widgetWithText(TextField, 'Backups to keep'),
      '9',
    );
    await tester.tap(find.text('Save'));
    await settle(tester);

    expect(find.text('Backup settings saved.'), findsOneWidget);
    final saved = await tester.runAsync(() => backupService.getConfig());
    expect(saved!.retentionCount, 9);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('Back Up Now creates a real backup that lists as Verified '
      'with the Manual trigger', (tester) async {
    await pumpPage(tester);
    expect(find.text('No backups yet.'), findsOneWidget);

    await tester.tap(find.text('Back Up Now'));
    await settle(tester);

    final files = await tester.runAsync(backupFiles);
    expect(files, hasLength(1));
    final fileName = path.basename(files!.single.path);
    // The reload future completes during real-async windows;
    // pump again so the rebuilt list actually renders.
    await settle(tester);
    expect(find.text(fileName), findsOneWidget);
    expect(find.textContaining('• Manual'), findsOneWidget);
    expect(find.text('Verified'), findsOneWidget);
    expect(find.text('Unverified'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets(
    'a sidecar-less backup file lists as Unverified, never Verified',
    (tester) async {
      final created = await tester.runAsync(
        () => backupService.createBackup(
          actorId: adminId,
          trigger: BackupTrigger.manual,
        ),
      );
      // A byte copy of a real backup but WITHOUT its sidecar: the
      // listing has nothing vouching for it, so it must not wear
      // the Verified badge.
      const orphanName = 'pharmacare-backup-20200101-000000.sqlite';
      await tester.runAsync(
        () => File(created!.path).copy(path.join(backupDir, orphanName)),
      );

      await pumpPage(tester);

      expect(find.text(created!.fileName), findsOneWidget);
      expect(find.text(orphanName), findsOneWidget);
      expect(find.text('Verified'), findsOneWidget);
      expect(find.text('Unverified'), findsOneWidget);
      expect(find.textContaining('• Unknown'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    },
  );

  testWidgets('Validate on a real backup reports success', (tester) async {
    final created = await tester.runAsync(
      () => backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      ),
    );
    await pumpPage(tester);

    final row = find.ancestor(
      of: find.text(created!.fileName),
      matching: find.byType(Card),
    );
    await tester.tap(find.descendant(of: row, matching: find.text('Validate')));
    await settle(tester);

    expect(find.textContaining('Backup is valid.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('Validate on a corrupted file surfaces the failure', (
    tester,
  ) async {
    const corruptName = 'pharmacare-backup-20200102-000000.sqlite';
    await tester.runAsync(
      () => File(
        path.join(backupDir, corruptName),
      ).writeAsBytes(List<int>.generate(512, (i) => (i * 37) % 251)),
    );

    await pumpPage(tester);
    expect(find.text(corruptName), findsOneWidget);
    expect(find.text('Unverified'), findsOneWidget);

    final row = find.ancestor(
      of: find.text(corruptName),
      matching: find.byType(Card),
    );
    await tester.tap(find.descendant(of: row, matching: find.text('Validate')));
    await settle(tester);

    // The page surfaces validation failure through _showError,
    // whose localizedErrorMessage maps the uncoded BackupException
    // to the generic operation-failed message (Phase E6 policy —
    // raw service text is never user copy).
    expect(find.text('Operation failed. Please try again.'), findsOneWidget);
    // A failed on-demand validation must not upgrade the badge:
    // the listing still reports only the sidecar state.
    expect(find.text('Verified'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('Restore through the confirm dialog restores the backed-up '
      'data and leaves a pre-restore safety backup', (tester) async {
    // Data set A: admin + pharmacist (seeded). Back it up, then
    // mutate to data set B.
    final created = await tester.runAsync(() async {
      final backup = await backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );
      await authDao.insertUser(
        UsersCompanion(
          id: drift.Value(UuidGenerator.v4()),
          pharmacyId: drift.Value(pharmacyId),
          roleId: drift.Value(adminRoleId),
          name: const drift.Value('Extra'),
          username: const drift.Value('extra'),
          passwordHash: const drift.Value('hash'),
        ),
      );
      expect(await db.select(db.users).get(), hasLength(3));
      return backup;
    });

    await pumpPage(tester, useRouter: true);
    expect(find.text(created!.fileName), findsOneWidget);

    await tester.tap(find.text('Restore'));
    await settle(tester);
    // The confirmation dialog names the file and requires the
    // acknowledgement before the destructive action is enabled.
    expect(find.text('Restore Backup'), findsOneWidget);
    expect(
      tester
          .widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Restore Database'),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('I understand current data will be replaced'));
    await tester.pump();
    await tester.tap(find.text('Restore Database'));
    // A restore does much more real IO than a backup (safety
    // backup, connection swap, reopen, verification) — give it
    // several settle rounds of real-async windows.
    for (var i = 0; i < 4; i++) {
      await settle(tester);
    }

    // The page signs out and routes to /login after a restore.
    expect(find.text('Login Screen'), findsOneWidget);

    // Data set A is back in the reopened database…
    final restoredDb = reloader.current;
    final restoredUsers = await tester.runAsync(
      () => restoredDb.select(restoredDb.users).get(),
    );
    expect(
      restoredUsers!.map((u) => u.username),
      containsAll(['admin', 'pharmacist']),
    );
    expect(restoredUsers, hasLength(2));

    // …and a pre-restore safety backup of data set B exists.
    final files = await tester.runAsync(backupFiles);
    expect(files!.length, greaterThanOrEqualTo(2));
    final safety = files.firstWhere(
      (f) => path.basename(f.path) != created.fileName,
    );
    final safetyValidation = await tester.runAsync(
      () => backupService.validateBackupFile(safety.path),
    );
    expect(safetyValidation!.valid, isTrue);
    await disposePage(tester);
  });

  testWidgets('no overflow at desktop and narrow widths', (tester) async {
    const longName =
        'pharmacare-backup-20261118-164431-a-rather-long-suffix.sqlite';
    await tester.runAsync(() async {
      await backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      );
      await File(
        path.join(backupDir, longName),
      ).writeAsBytes(List<int>.generate(256, (i) => i % 253));
    });

    for (final size in const [
      Size(1440, 900),
      Size(1024, 768),
      Size(768, 600),
      Size(640, 800),
    ]) {
      await pumpPage(tester, size: size);
      expect(find.text(longName), findsOneWidget, reason: 'at $size');
      expect(tester.takeException(), isNull, reason: 'at $size');
      await disposePage(tester);
    }
  });

  testWidgets('Arabic RTL renders without overflow at 640', (tester) async {
    await tester.runAsync(
      () => backupService.createBackup(
        actorId: adminId,
        trigger: BackupTrigger.manual,
      ),
    );
    await pumpPage(
      tester,
      size: const Size(640, 800),
      locale: const Locale('ar'),
    );

    final context = tester.element(find.byType(BackupsPage));
    expect(Directionality.of(context), TextDirection.rtl);
    expect(find.text('إنشاء نسخة احتياطية الآن'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
