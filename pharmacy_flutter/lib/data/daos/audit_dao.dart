import 'package:drift/drift.dart';

import '../database/database.dart';

class AuditLogWithUser {
  final AuditLog log;
  // Nullable: system-generated audit entries have no acting user.
  final User? user;

  const AuditLogWithUser({required this.log, required this.user});
}

abstract class IAuditDao {
  Future<AuditLog> insert(AuditLogsCompanion entry);
  Future<List<AuditLogWithUser>> getAll(
    String pharmacyId, {
    String? entityType,
    String? actorId,
    int limit = 100,
    String? action,
    int? fromMs,
    int? toMs,
    int offset = 0,
    bool systemOnly = false,
  });

  /// Number of audit rows in [pharmacyId] matching exactly the same
  /// filter set as [getAll] (Phase E5: the viewer pages against this
  /// total instead of loading the whole history to count it).
  Future<int> count(
    String pharmacyId, {
    String? entityType,
    String? actorId,
    String? action,
    int? fromMs,
    int? toMs,
    bool systemOnly = false,
  });
}

class AuditDao implements IAuditDao {
  final AppDatabase _db;

  const AuditDao(this._db);

  @override
  Future<AuditLog> insert(AuditLogsCompanion entry) async {
    return _db.into(_db.auditLogs).insertReturning(entry);
  }

  /// Shared WHERE composition for [getAll] and [count] so the two can
  /// never disagree about what a filter means.
  ///
  /// Filter semantics (Phase E5):
  /// - [pharmacyId] is ALWAYS applied: audit rows never leak across
  ///   pharmacies.
  /// - [action] matches the exact stored action string.
  /// - [fromMs]/[toMs] are INCLUSIVE epoch-ms bounds on `createdAt`.
  /// - [systemOnly] matches system-generated rows: `actorId IS NULL`
  ///   OR the literal `'system'` actor id that BackupService writes
  ///   for scheduled (actor-less) backups. When [systemOnly] is true,
  ///   [actorId] is ignored.
  Expression<bool> _filters(
    String pharmacyId, {
    String? entityType,
    String? actorId,
    String? action,
    int? fromMs,
    int? toMs,
    bool systemOnly = false,
  }) {
    var where = _db.auditLogs.pharmacyId.equals(pharmacyId);
    if (entityType != null && entityType.isNotEmpty) {
      where = where & _db.auditLogs.entityType.equals(entityType);
    }
    if (systemOnly) {
      where =
          where &
          (_db.auditLogs.actorId.isNull() |
              _db.auditLogs.actorId.equals('system'));
    } else if (actorId != null && actorId.isNotEmpty) {
      where = where & _db.auditLogs.actorId.equals(actorId);
    }
    if (action != null && action.isNotEmpty) {
      where = where & _db.auditLogs.action.equals(action);
    }
    if (fromMs != null) {
      where = where & _db.auditLogs.createdAt.isBiggerOrEqualValue(fromMs);
    }
    if (toMs != null) {
      where = where & _db.auditLogs.createdAt.isSmallerOrEqualValue(toMs);
    }
    return where;
  }

  @override
  Future<List<AuditLogWithUser>> getAll(
    String pharmacyId, {
    String? entityType,
    String? actorId,
    int limit = 100,
    String? action,
    int? fromMs,
    int? toMs,
    int offset = 0,
    bool systemOnly = false,
  }) async {
    final query = _db.select(_db.auditLogs).join([
      leftOuterJoin(_db.users, _db.users.id.equalsExp(_db.auditLogs.actorId)),
    ])..where(
      _filters(
        pharmacyId,
        entityType: entityType,
        actorId: actorId,
        action: action,
        fromMs: fromMs,
        toMs: toMs,
        systemOnly: systemOnly,
      ),
    );

    query
      ..orderBy([
        OrderingTerm.desc(_db.auditLogs.createdAt),
        // Stable tiebreak: rows written in the same millisecond keep a
        // deterministic order across pages.
        OrderingTerm.desc(_db.auditLogs.id),
      ])
      ..limit(limit, offset: offset);

    final rows = await query.get();
    return rows.map((r) {
      return AuditLogWithUser(
        log: r.readTable(_db.auditLogs),
        user: r.readTableOrNull(_db.users),
      );
    }).toList();
  }

  @override
  Future<int> count(
    String pharmacyId, {
    String? entityType,
    String? actorId,
    String? action,
    int? fromMs,
    int? toMs,
    bool systemOnly = false,
  }) async {
    final countExp = _db.auditLogs.id.count();
    final query = _db.selectOnly(_db.auditLogs)
      ..addColumns([countExp])
      ..where(
        _filters(
          pharmacyId,
          entityType: entityType,
          actorId: actorId,
          action: action,
          fromMs: fromMs,
          toMs: toMs,
          systemOnly: systemOnly,
        ),
      );
    final row = await query.getSingle();
    return row.read(countExp) ?? 0;
  }
}
