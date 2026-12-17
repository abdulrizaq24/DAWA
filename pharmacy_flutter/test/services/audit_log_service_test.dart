import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/audit_log_service.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';

/// Phase E5: AuditLogService authorization and scoping. The viewer is
/// Admin-only (decision D-4) and the enforcement lives HERE, in the
/// service layer — these tests call the service directly, with no UI,
/// exactly as a bypass attempt would.
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late AuditDao auditDao;
  late AuditLogService service;

  final pharmacyId = UuidGenerator.v4();
  final otherPharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final inactiveAdminId = UuidGenerator.v4();

  Future<void> seedAuditRow({
    required String pharmacy,
    String? actorId,
    required String action,
    int createdAt = 1000,
    String? newValues,
  }) {
    return auditDao.insert(
      AuditLogsCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacy),
        actorId: drift.Value(actorId),
        action: drift.Value(action),
        entityType: const drift.Value('user'),
        newValues: drift.Value(newValues),
        createdAt: drift.Value(createdAt),
      ),
    );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    auditDao = AuditDao(db);
    service = AuditLogService(
      auditDao,
      authDao,
      AuthorizationService(authDao),
    );

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Audit Pharmacy'),
      ),
    );
    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(otherPharmacyId),
        name: const drift.Value('Other Pharmacy'),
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

    Future<void> addUser(
      String id,
      String pharmacy,
      String roleId,
      String name,
      String username, {
      bool isActive = true,
    }) {
      return authDao.insertUser(
        UsersCompanion(
          id: drift.Value(id),
          pharmacyId: drift.Value(pharmacy),
          roleId: drift.Value(roleId),
          name: drift.Value(name),
          username: drift.Value(username),
          passwordHash: const drift.Value('hash'),
          isActive: drift.Value(isActive),
        ),
      );
    }

    await addUser(adminId, pharmacyId, adminRole.id, 'Admin', 'admin');
    await addUser(
      pharmacistId,
      pharmacyId,
      pharmacistRole.id,
      'Pharmacist',
      'pharmacist',
    );
    await addUser(
      inactiveAdminId,
      pharmacyId,
      adminRole.id,
      'Inactive Admin',
      'inactive-admin',
      isActive: false,
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('authorization (direct service calls)', () {
    test('admin can read entries', () async {
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: adminId,
        action: 'user.created',
      );
      final page = await service.getEntries(adminId);
      expect(page.entries, hasLength(1));
      expect(page.totalCount, 1);
    });

    test('pharmacist is rejected on getEntries', () async {
      await expectLater(
        service.getEntries(pharmacistId),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('pharmacist is rejected on getActorOptions', () async {
      await expectLater(
        service.getActorOptions(pharmacistId),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('unknown actor is rejected', () async {
      await expectLater(
        service.getEntries('no-such-user'),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('inactive admin is rejected', () async {
      await expectLater(
        service.getEntries(inactiveAdminId),
        throwsA(isA<AuthorizationException>()),
      );
    });
  });

  group('pharmacy scoping', () {
    test('entries and totals only ever cover the actor pharmacy', () async {
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: adminId,
        action: 'user.created',
      );
      await seedAuditRow(
        pharmacy: otherPharmacyId,
        actorId: adminId,
        action: 'user.created',
      );
      await seedAuditRow(
        pharmacy: otherPharmacyId,
        actorId: adminId,
        action: 'patient.created',
      );

      final page = await service.getEntries(adminId);
      expect(page.totalCount, 1);
      expect(page.entries.single.action, 'user.created');
    });

    test('actor options list only the actor pharmacy users', () async {
      final options = await service.getActorOptions(adminId);
      final names = options.map((o) => o.name).toSet();
      expect(names, {'Admin', 'Pharmacist', 'Inactive Admin'});
    });
  });

  group('paging and filters', () {
    test('pages of 50 with a truthful hasMore and total', () async {
      for (var i = 0; i < 55; i++) {
        await seedAuditRow(
          pharmacy: pharmacyId,
          actorId: adminId,
          action: 'user.activated',
          createdAt: 1000 + i,
        );
      }
      final first = await service.getEntries(adminId, page: 0);
      expect(first.entries, hasLength(AuditLogService.pageSize));
      expect(first.totalCount, 55);
      expect(first.hasMore, isTrue);

      final second = await service.getEntries(adminId, page: 1);
      expect(second.entries, hasLength(5));
      expect(second.totalCount, 55);
      expect(second.hasMore, isFalse);

      // Newest first across the page boundary.
      expect(
        first.entries.first.timestampMs,
        greaterThan(second.entries.last.timestampMs),
      );
    });

    test('action and actor filters pass through to the DAO', () async {
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: adminId,
        action: 'user.created',
        createdAt: 1000,
      );
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: pharmacistId,
        action: 'user.created',
        createdAt: 2000,
      );
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: adminId,
        action: 'patient.created',
        createdAt: 3000,
      );

      final byAction = await service.getEntries(
        adminId,
        action: 'patient.created',
      );
      expect(byAction.totalCount, 1);

      final byActor = await service.getEntries(
        adminId,
        actorIdFilter: pharmacistId,
      );
      expect(byActor.totalCount, 1);
      expect(byActor.entries.single.timestampMs, 2000);

      final system = await service.getEntries(adminId, systemOnly: true);
      expect(system.totalCount, 0);
    });

    test('system rows are returned under systemOnly', () async {
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: null,
        action: 'database.backup_created',
        createdAt: 1000,
      );
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: 'system',
        action: 'database.backup_created',
        createdAt: 2000,
      );
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: adminId,
        action: 'user.created',
        createdAt: 3000,
      );

      final system = await service.getEntries(adminId, systemOnly: true);
      expect(system.totalCount, 2);
      // System rows have no resolvable actor name.
      expect(system.entries.every((e) => e.actorName == null), isTrue);
    });

    test('date range covers whole pharmacy-calendar days inclusively', () async {
      // Midday UTC instants keep the calendar day identical in the
      // default test timezone (Africa/Khartoum, UTC+2, no DST).
      final day = DateTime.utc(2026, 5, 10, 12);
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: adminId,
        action: 'user.created',
        createdAt: day.millisecondsSinceEpoch,
      );
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: adminId,
        action: 'user.created',
        createdAt: DateTime.utc(2026, 5, 12, 12).millisecondsSinceEpoch,
      );

      final ranged = await service.getEntries(
        adminId,
        fromDay: DateTime.utc(2026, 5, 10),
        toDay: DateTime.utc(2026, 5, 10),
      );
      expect(ranged.totalCount, 1);
      expect(ranged.entries.single.timestampMs, day.millisecondsSinceEpoch);
    });
  });

  group('DTO mapping', () {
    test('entries carry actor name, label key, and sanitized summary', () async {
      await seedAuditRow(
        pharmacy: pharmacyId,
        actorId: adminId,
        action: 'patient.created',
        newValues:
            '{"patientNumber":"P1","firstName":"Hidden","lastName":"Name"}',
      );
      final page = await service.getEntries(adminId);
      final entry = page.entries.single;
      expect(entry.actorName, 'Admin');
      expect(entry.actionLabelKey, 'auditAction.patient.created');
      // Patient payloads produce NO summary fields (see the payload
      // safety suite for the full sentinel coverage).
      expect(entry.summary, isEmpty);
    });

    test('the action catalog holds exactly the 37 written actions', () {
      expect(AuditLogService.actionCatalog, hasLength(37));
      expect(AuditLogService.actionCatalog.toSet(), hasLength(37));
    });
  });
}
