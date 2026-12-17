import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';

/// Phase E5: AuditDao filter/pagination/count coverage for the Audit
/// Log Viewer. The DAO additions are purely additive reads — the
/// write path (`insert`) and the historical getAll defaults are
/// exercised here too and must behave exactly as before.
void main() {
  late AppDatabase db;
  late AuditDao dao;

  const pharmacyId = 'ph-audit';
  const otherPharmacyId = 'ph-other';
  const adminId = 'user-admin';
  const pharmacistId = 'user-pharmacist';

  Future<void> seedRow({
    required String id,
    String pharmacy = pharmacyId,
    String? actorId,
    required String action,
    String entityType = 'user',
    int createdAt = 1000,
  }) {
    return dao.insert(
      AuditLogsCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacy),
        actorId: drift.Value(actorId),
        action: drift.Value(action),
        entityType: drift.Value(entityType),
        createdAt: drift.Value(createdAt),
      ),
    );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = AuditDao(db);

    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('Audit Pharmacy'),
          ),
        );
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(otherPharmacyId),
            name: drift.Value('Other Pharmacy'),
          ),
        );
    // Roles first (users.role_id is a foreign key), then users —
    // users exist only so the actor join can resolve names; audit
    // rows may also reference actors that do not exist here at all.
    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-admin'),
            name: drift.Value(RoleName.admin),
          ),
        );
    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-pharmacist'),
            name: drift.Value(RoleName.pharmacist),
          ),
        );
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value(adminId),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-admin'),
            name: drift.Value('Admin'),
            username: drift.Value('admin'),
            passwordHash: drift.Value('hash'),
          ),
        );
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value(pharmacistId),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-pharmacist'),
            name: drift.Value('Pharmacist'),
            username: drift.Value('pharmacist'),
            passwordHash: drift.Value('hash'),
          ),
        );
  });

  tearDown(() async {
    await db.close();
  });

  test('action filter matches the exact stored string', () async {
    await seedRow(id: 'r1', actorId: adminId, action: 'user.created');
    await seedRow(id: 'r2', actorId: adminId, action: 'user.updated');
    await seedRow(id: 'r3', actorId: adminId, action: 'patient.created');

    final rows = await dao.getAll(pharmacyId, action: 'user.created');
    expect(rows.map((r) => r.log.id), ['r1']);
    expect(await dao.count(pharmacyId, action: 'user.created'), 1);
    expect(await dao.count(pharmacyId, action: 'user.missing'), 0);
  });

  test('actor filter matches one user only', () async {
    await seedRow(id: 'r1', actorId: adminId, action: 'user.created');
    await seedRow(id: 'r2', actorId: pharmacistId, action: 'user.created');
    await seedRow(id: 'r3', actorId: null, action: 'user.created');

    final rows = await dao.getAll(pharmacyId, actorId: pharmacistId);
    expect(rows.map((r) => r.log.id), ['r2']);
    expect(await dao.count(pharmacyId, actorId: pharmacistId), 1);
  });

  test('systemOnly matches null actors AND the literal system actor, '
      'and ignores a specific actorId', () async {
    await seedRow(id: 'r-null', actorId: null, action: 'database.x');
    await seedRow(id: 'r-sys', actorId: 'system', action: 'database.x');
    await seedRow(id: 'r-user', actorId: adminId, action: 'database.x');

    final rows = await dao.getAll(pharmacyId, systemOnly: true);
    expect(rows.map((r) => r.log.id).toSet(), {'r-null', 'r-sys'});
    expect(await dao.count(pharmacyId, systemOnly: true), 2);

    // systemOnly wins over a simultaneously supplied actorId.
    final withActor = await dao.getAll(
      pharmacyId,
      systemOnly: true,
      actorId: adminId,
    );
    expect(withActor.map((r) => r.log.id).toSet(), {'r-null', 'r-sys'});
  });

  test('date-range bounds are inclusive on createdAt', () async {
    await seedRow(id: 'r1', action: 'user.created', createdAt: 1000);
    await seedRow(id: 'r2', action: 'user.created', createdAt: 2000);
    await seedRow(id: 'r3', action: 'user.created', createdAt: 3000);

    // Both boundary rows are included; the outside row is not.
    final rows = await dao.getAll(pharmacyId, fromMs: 2000, toMs: 3000);
    expect(rows.map((r) => r.log.id), ['r3', 'r2']);
    expect(await dao.count(pharmacyId, fromMs: 2000, toMs: 3000), 2);

    // A degenerate single-millisecond range matches exactly that row.
    final single = await dao.getAll(pharmacyId, fromMs: 1000, toMs: 1000);
    expect(single.map((r) => r.log.id), ['r1']);

    // Open-ended ranges behave as one-sided bounds.
    expect(
      (await dao.getAll(pharmacyId, fromMs: 2000)).map((r) => r.log.id),
      ['r3', 'r2'],
    );
    expect(
      (await dao.getAll(pharmacyId, toMs: 2000)).map((r) => r.log.id),
      ['r2', 'r1'],
    );
  });

  test('pagination slices without overlap, newest first', () async {
    for (var i = 1; i <= 7; i++) {
      await seedRow(
        id: 'r$i',
        actorId: adminId,
        action: 'user.created',
        createdAt: i * 1000,
      );
    }

    final page0 = await dao.getAll(pharmacyId, limit: 3, offset: 0);
    final page1 = await dao.getAll(pharmacyId, limit: 3, offset: 3);
    final page2 = await dao.getAll(pharmacyId, limit: 3, offset: 6);

    expect(page0.map((r) => r.log.id), ['r7', 'r6', 'r5']);
    expect(page1.map((r) => r.log.id), ['r4', 'r3', 'r2']);
    expect(page2.map((r) => r.log.id), ['r1']);
    final all = [...page0, ...page1, ...page2].map((r) => r.log.id).toSet();
    expect(all, hasLength(7));
  });

  test('count matches the unfiltered and combined-filter totals', () async {
    await seedRow(id: 'r1', actorId: adminId, action: 'user.created');
    await seedRow(id: 'r2', actorId: adminId, action: 'user.updated');
    await seedRow(
      id: 'r3',
      actorId: pharmacistId,
      action: 'user.created',
      createdAt: 5000,
    );

    expect(await dao.count(pharmacyId), 3);
    expect(await dao.count(pharmacyId, actorId: adminId), 2);
    expect(
      await dao.count(pharmacyId, actorId: adminId, action: 'user.created'),
      1,
    );
    expect(await dao.count(pharmacyId, fromMs: 4000), 1);
  });

  test('pharmacy isolation: other pharmacies never leak', () async {
    await seedRow(id: 'r1', actorId: adminId, action: 'user.created');
    await seedRow(
      id: 'r2',
      pharmacy: otherPharmacyId,
      actorId: adminId,
      action: 'user.created',
    );

    final rows = await dao.getAll(pharmacyId);
    expect(rows.map((r) => r.log.id), ['r1']);
    expect(await dao.count(pharmacyId), 1);
    expect(await dao.count(otherPharmacyId), 1);
  });

  test('nullable actor joins: missing actors resolve to a null user '
      'without crashing', () async {
    await seedRow(id: 'r-null', actorId: null, action: 'database.x');
    await seedRow(id: 'r-sys', actorId: 'system', action: 'database.x');
    // An actor id that exists only in ANOTHER database (the
    // post-restore case): the join must yield null, not throw.
    await seedRow(id: 'r-ghost', actorId: 'ghost-user', action: 'database.x');
    await seedRow(id: 'r-real', actorId: adminId, action: 'database.x');

    final rows = await dao.getAll(pharmacyId);
    final byId = {for (final r in rows) r.log.id: r};
    expect(byId['r-null']!.user, isNull);
    expect(byId['r-sys']!.user, isNull);
    expect(byId['r-ghost']!.user, isNull);
    expect(byId['r-real']!.user?.name, 'Admin');
  });

  test('unfiltered getAll keeps its historical contract', () async {
    // Default limit (100) and newest-first order, exactly as the
    // pre-E5 implementation behaved for its (previously zero)
    // production callers.
    for (var i = 1; i <= 3; i++) {
      await seedRow(
        id: 'r$i',
        actorId: adminId,
        action: 'user.created',
        createdAt: i * 1000,
      );
    }
    final rows = await dao.getAll(pharmacyId);
    expect(rows.map((r) => r.log.id), ['r3', 'r2', 'r1']);
    expect(rows.first.user?.username, 'admin');
  });

  test('entityType filter still composes with the new filters', () async {
    await seedRow(
      id: 'r1',
      actorId: adminId,
      action: 'patient.created',
      entityType: 'patient',
      createdAt: 2000,
    );
    await seedRow(id: 'r2', actorId: adminId, action: 'user.created');
    final rows = await dao.getAll(pharmacyId, entityType: 'patient');
    expect(rows.map((r) => r.log.id), ['r1']);
  });
}
