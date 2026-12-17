import 'dart:convert';

import '../core/utils/formatters.dart';
import '../core/utils/pharmacy_time.dart';
import '../core/utils/scaled_values.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import 'authorization_service.dart';

/// One sanitized label/value pair rendered under an audit entry.
///
/// [labelKey] is a localization key resolved by the page; [value] is
/// already display-safe by construction of [AuditPayloadFormatter].
class AuditSummaryField {
  final String labelKey;
  final String value;

  const AuditSummaryField({required this.labelKey, required this.value});
}

/// Display DTO for one audit-log row (Phase E5).
///
/// The UI receives ONLY this shape — never the raw `oldValues` /
/// `newValues` JSON — so payload minimization is enforced here, in the
/// service layer, not by hoping a widget hides something.
class AuditLogEntryView {
  final String id;
  final int timestampMs;

  /// Display name of the acting user, or null when the row has no
  /// resolvable actor (system-generated rows, the literal `'system'`
  /// actor written for scheduled backups, and actors that exist only
  /// in another database after a restore). The page renders a
  /// localized "System" label for null.
  final String? actorName;
  final String action;

  /// Localization key for the action's label (`auditAction.<action>`).
  /// Unknown actions keep their computed key; the page falls back to a
  /// generic localized label when the key has no translation.
  final String actionLabelKey;
  final String entityType;
  final List<AuditSummaryField> summary;

  const AuditLogEntryView({
    required this.id,
    required this.timestampMs,
    required this.actorName,
    required this.action,
    required this.actionLabelKey,
    required this.entityType,
    required this.summary,
  });
}

/// One bounded page of audit entries plus the filtered total.
class AuditLogPage {
  final List<AuditLogEntryView> entries;
  final int totalCount;
  final int page;
  final bool hasMore;

  const AuditLogPage({
    required this.entries,
    required this.totalCount,
    required this.page,
    required this.hasMore,
  });
}

/// A pharmacy user offered in the viewer's actor filter.
class AuditActorOption {
  final String id;
  final String name;

  const AuditActorOption({required this.id, required this.name});
}

/// Read service behind the Admin-only Audit Log Viewer (Phase E5,
/// decision D-4).
///
/// EVERY public method first resolves the actor through
/// [AuthorizationService.requirePermission] with
/// [Permission.viewAuditLog] (Admin only): an unauthorized caller —
/// pharmacist, unknown id, deactivated user — gets an
/// [AuthorizationException] even if it bypasses the router guard and
/// the hidden navigation entry entirely. Pharmacy scoping always comes
/// from the resolved actor's own pharmacy, never from a parameter.
///
/// Coverage honesty: the audit log is a security and management
/// trail. Normal sales, purchase receiving, and stock adjustments
/// write NO audit rows; a prescription dispense writes exactly one
/// `prescription.dispensed` traceability row per operation (Phase F).
/// This viewer is still deliberately NOT a complete operational
/// transaction history.
class AuditLogService {
  /// Fixed viewer page size: bounded loading, never the whole history.
  static const int pageSize = 50;

  /// The complete catalog of audit actions written by the current
  /// codebase (31). The viewer's action filter offers exactly these;
  /// the DAO filters by exact stored string. Historical rows with any
  /// other action still render via the formatter's safe fallback.
  static const List<String> actionCatalog = [
    'user.created',
    'user.updated',
    'user.role_changed',
    'user.activated',
    'user.deactivated',
    'user.password_reset',
    'user.password_changed',
    'patient.created',
    'patient.updated',
    'patient.activated',
    'patient.deactivated',
    'medicine.created',
    'medicine.updated',
    'medicine.activated',
    'medicine.deactivated',
    'category.created',
    'category.updated',
    'category.activated',
    'category.deactivated',
    'supplier.created',
    'supplier.updated',
    'supplier.activated',
    'supplier.deactivated',
    'database.backup_created',
    'database.restore_started',
    'database.restore_completed',
    'database.restore_failed',
    'pharmacy.settings_updated',
    'prescription.cancelled',
    'purchase_order.cancelled',
    'sale.restricted_medicine_blocked',
    'user.sales_pin_set',
    'user.sales_pin_removed',
    'user.photo_updated',
    'user.photo_removed',
    'pharmacy.data_reset',
    'pharmacy.sales_pin_lockout',
  ];

  final IAuditDao _auditDao;
  final IAuthDao _authDao;
  final AuthorizationService _authz;

  const AuditLogService(this._auditDao, this._authDao, this._authz);

  /// One page of sanitized audit entries for the actor's pharmacy,
  /// newest first.
  ///
  /// [fromDay]/[toDay] are whole pharmacy-calendar days (converted via
  /// [PharmacyTime.dayRangeMs]): the range includes every row from
  /// pharmacy-local midnight of [fromDay] through the last millisecond
  /// of [toDay], inclusive.
  Future<AuditLogPage> getEntries(
    String actorId, {
    String? action,
    String? actorIdFilter,
    bool systemOnly = false,
    DateTime? fromDay,
    DateTime? toDay,
    int page = 0,
  }) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.viewAuditLog,
    );
    final pharmacyId = actor.user.pharmacyId;

    final fromMs = fromDay == null
        ? null
        : PharmacyTime.dayRangeMs(fromDay).startMs;
    final toMs = toDay == null
        ? null
        : PharmacyTime.dayRangeMs(toDay).endMs - 1;

    final totalCount = await _auditDao.count(
      pharmacyId,
      actorId: actorIdFilter,
      action: action,
      fromMs: fromMs,
      toMs: toMs,
      systemOnly: systemOnly,
    );
    final rows = await _auditDao.getAll(
      pharmacyId,
      actorId: actorIdFilter,
      action: action,
      fromMs: fromMs,
      toMs: toMs,
      limit: pageSize,
      offset: page * pageSize,
      systemOnly: systemOnly,
    );

    return AuditLogPage(
      entries: [for (final row in rows) AuditPayloadFormatter.toView(row)],
      totalCount: totalCount,
      page: page,
      hasMore: (page + 1) * pageSize < totalCount,
    );
  }

  /// The actor's pharmacy users, for the actor filter dropdown.
  /// Permission-gated exactly like [getEntries].
  Future<List<AuditActorOption>> getActorOptions(String actorId) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.viewAuditLog,
    );
    final users = await _authDao.listUsers(actor.user.pharmacyId);
    final options = [
      for (final user in users) AuditActorOption(id: user.id, name: user.name),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return options;
  }
}

/// Maps stored audit rows to display DTOs under an explicit
/// per-category safe-display policy (Phase E5, brief §4).
///
/// The formatter is defensive by construction: it never throws, any
/// malformed or unexpected payload shape falls back to an empty
/// summary (the entry still shows actor, action label, and timestamp),
/// and no code path copies a raw payload into the DTO.
///
/// Policy per category, matched against the REAL writer shapes
/// (UserManagementService, PatientService, MasterDataService,
/// SettingsService, PrescriptionService/PurchaseService cancellation,
/// SaleService blocked-sale audit, BackupService/RestoreService):
/// - `patient.*` → NO payload fields, ever. Patient names, DOB,
///   patient numbers, and contact data stay out of the viewer.
/// - `pharmacy.settings_updated` → changed field NAMES only (the
///   stored `newValues` map's keys; its values include phone, email,
///   and license old/new pairs and are never read).
/// - `prescription.cancelled` / `purchase_order.cancelled` →
///   previousStatus and newStatus only. The staff-entered free-text
///   `reason` is NEVER included.
/// - `prescription.dispensed` (Phase F) → invoice number, sale id,
///   and the dispensed items (medicine name + quantity). The writer
///   stores no patient data in this payload; only those allowlisted
///   keys are read, so nothing else can surface.
/// - `batch.expiry_corrected` (Feature B) → the medicine id
///   reference and the expiry transition previous → new. The stored
///   staff-entered correction `reason` is NEVER included — the same
///   rule as cancellations.
/// - `sale.restricted_medicine_blocked` (newValues is a JSON ARRAY)
///   → item count + distinct restriction statuses. No medicine names
///   or ids.
/// - `database.*` → an allowlist of operational metadata: file
///   basenames (any directory portion stripped), byte sizes, schema
///   version numbers, restore stage, rollback flag. Absolute paths
///   and every other key are dropped.
/// - `user.*` → target name/username, and role old → new for
///   `user.role_changed`. Password actions store empty payloads by
///   design and show no fields.
/// - `medicine.*` / `category.*` / `supplier.*` → entity name, plus
///   for `*.updated` the NAMES of fields whose stored old/new values
///   differ (values themselves — prices included — are never shown).
/// - Unknown actions → empty summary (generic fallback).
///
/// Additionally, in every category, any payload key whose name
/// suggests credential material (password / hash / secret / token,
/// case-insensitive) is skipped before it can reach a summary.
class AuditPayloadFormatter {
  AuditPayloadFormatter._();

  static final RegExp _credentialKeyPattern = RegExp(
    r'password|passwd|hash|secret|token',
    caseSensitive: false,
  );

  static bool _isCredentialKey(String key) =>
      _credentialKeyPattern.hasMatch(key);

  static AuditLogEntryView toView(AuditLogWithUser row) {
    final log = row.log;
    var summary = const <AuditSummaryField>[];
    try {
      summary = _summarize(log.action, log.oldValues, log.newValues);
    } on Object {
      // A hostile or corrupt payload must never break the viewer:
      // the entry renders with the generic (empty) summary instead.
      summary = const <AuditSummaryField>[];
    }
    return AuditLogEntryView(
      id: log.id,
      timestampMs: log.createdAt,
      actorName: row.user?.name,
      action: log.action,
      actionLabelKey: 'auditAction.${log.action}',
      entityType: log.entityType,
      summary: summary,
    );
  }

  static List<AuditSummaryField> _summarize(
    String action,
    String? oldRaw,
    String? newRaw,
  ) {
    if (action.startsWith('patient.')) {
      // Deliberately nothing: see the class policy.
      return const [];
    }
    if (action == 'pharmacy.settings_updated') {
      return _settingsSummary(newRaw);
    }
    if (action == 'prescription.dispensed') {
      return _dispensedSummary(newRaw);
    }
    if (action == 'batch.expiry_corrected') {
      return _expiryCorrectionSummary(newRaw);
    }
    if (action == 'medicine.price_overridden' ||
        action == 'medicine.price_auto_resumed') {
      return _priceChangeSummary(newRaw);
    }
    if (action == 'prescription.cancelled' ||
        action == 'purchase_order.cancelled') {
      return _cancellationSummary(newRaw);
    }
    if (action == 'sale.restricted_medicine_blocked') {
      return _blockedSaleSummary(newRaw);
    }
    if (action.startsWith('database.')) {
      return _databaseSummary(newRaw);
    }
    if (action.startsWith('user.')) {
      return _userSummary(action, oldRaw, newRaw);
    }
    if (action.startsWith('medicine.') ||
        action.startsWith('category.') ||
        action.startsWith('supplier.')) {
      return _masterDataSummary(action, oldRaw, newRaw);
    }
    return const [];
  }

  // -------------------------------------------------------------------
  // Payload decoding helpers (never throw)
  // -------------------------------------------------------------------

  static Object? _decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } on Object {
      return null;
    }
  }

  static Map<String, Object?>? _decodeMap(String? raw) {
    final decoded = _decode(raw);
    if (decoded is Map) return decoded.cast<String, Object?>();
    return null;
  }

  static String? _stringValue(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is String && value.isNotEmpty ? value : null;
  }

  static String _baseName(String path) {
    final parts = path.split(RegExp(r'[/\\]'));
    for (var i = parts.length - 1; i >= 0; i--) {
      if (parts[i].isNotEmpty) return parts[i];
    }
    return path;
  }

  // -------------------------------------------------------------------
  // Per-category summaries
  // -------------------------------------------------------------------

  /// Settings: changed field NAMES only. The stored shape is the
  /// changes map itself (`{field: {old, new}}` as `newValues`); a
  /// nested `changedFields` map/list shape is also accepted
  /// defensively. Values are never read.
  static List<AuditSummaryField> _settingsSummary(String? newRaw) {
    final map = _decodeMap(newRaw);
    if (map == null) return const [];
    final names = <String>[];
    final nested = map['changedFields'];
    if (nested is Map) {
      names.addAll(nested.keys.map((k) => '$k'));
    } else if (nested is List) {
      names.addAll(nested.whereType<String>());
    } else {
      names.addAll(map.keys);
    }
    final safe = [
      for (final name in names)
        if (!_isCredentialKey(name)) name,
    ];
    if (safe.isEmpty) return const [];
    return [
      AuditSummaryField(
        labelKey: 'auditFieldChangedFields',
        value: safe.join(', '),
      ),
    ];
  }

  /// Prescription dispensing traceability (Phase F): the sale
  /// reference (invoice number + sale id) and the items dispensed in
  /// that operation (medicine name + quantity). The writer's payload
  /// contains NO patient data by construction, and only the
  /// allowlisted keys below are ever read — unexpected extra keys,
  /// sensitive or otherwise, can never reach the screen. Malformed
  /// items (non-list, non-map entries, missing name, non-numeric
  /// quantity) are skipped individually; a wholly undecodable payload
  /// yields an empty summary like every other category.
  static List<AuditSummaryField> _dispensedSummary(String? newRaw) {
    final map = _decodeMap(newRaw);
    if (map == null) return const [];
    final fields = <AuditSummaryField>[];
    final invoice = _stringValue(map, 'invoiceNumber');
    if (invoice != null) {
      fields.add(AuditSummaryField(labelKey: 'invoiceNo', value: invoice));
    }
    final saleId = _stringValue(map, 'saleId');
    if (saleId != null) {
      fields.add(
        AuditSummaryField(labelKey: 'auditFieldSaleId', value: saleId),
      );
    }
    final items = map['items'];
    if (items is List) {
      for (final item in items) {
        if (item is! Map) continue;
        final name = item['medicineName'];
        final quantity = item['quantity'];
        if (name is String && name.isNotEmpty && quantity is num) {
          fields.add(
            AuditSummaryField(
              labelKey: 'items',
              value: '$name × ${_formatQuantity(quantity)}',
            ),
          );
        }
      }
    }
    return fields;
  }

  /// Display form for a dispensed quantity: whole values render
  /// without a decimal tail (`4`, not `4.0`); fractional sale-unit
  /// quantities keep their exact value (`2.5`).
  static String _formatQuantity(num quantity) {
    if (quantity == quantity.roundToDouble()) {
      return quantity.toInt().toString();
    }
    return quantity.toString();
  }

  /// Batch expiry correction (Feature B): the medicine id reference
  /// and the expiry transition previous → new, rendered as the
  /// stored `yyyy-MM-dd` strings. Only the allowlisted keys below
  /// are read — the stored correction `reason` is never surfaced
  /// (the cancellation rule), and a malformed payload degrades to a
  /// partial or empty summary like every other category.
  static List<AuditSummaryField> _expiryCorrectionSummary(String? newRaw) {
    final map = _decodeMap(newRaw);
    if (map == null) return const [];
    final fields = <AuditSummaryField>[];
    final medicineId = _stringValue(map, 'medicineId');
    if (medicineId != null) {
      fields.add(
        AuditSummaryField(labelKey: 'auditFieldMedicineId', value: medicineId),
      );
    }
    final previous = _stringValue(map, 'previousExpiryDate');
    final next = _stringValue(map, 'newExpiryDate');
    if (next != null) {
      fields.add(
        AuditSummaryField(
          labelKey: 'auditFieldExpiryDate',
          value: previous == null ? next : '$previous → $next',
        ),
      );
    }
    return fields;
  }

  /// Automatic Selling Price actions (override / return to
  /// automatic): the medicine name and the price transition
  /// previous → new, formatted as currency. The payload prices are
  /// storage (×100) integers. Only the allowlisted keys below are
  /// read — the override `reason` stored in the payload is NEVER
  /// surfaced (the cancellation rule), and a malformed payload
  /// degrades to a partial or empty summary like every other
  /// category.
  static List<AuditSummaryField> _priceChangeSummary(String? newRaw) {
    final map = _decodeMap(newRaw);
    if (map == null) return const [];
    final fields = <AuditSummaryField>[];
    final name = _stringValue(map, 'medicineName');
    if (name != null) {
      fields.add(AuditSummaryField(labelKey: 'auditFieldName', value: name));
    }
    final previous = map['previousPrice'];
    final next = map['newPrice'];
    if (next is num) {
      final nextText = AppFormatters.currency(
        ScaledValueConverter.storageToMoney(next.toInt()),
      );
      fields.add(
        AuditSummaryField(
          labelKey: 'auditFieldPrice',
          value: previous is num
              ? '${AppFormatters.currency(ScaledValueConverter.storageToMoney(previous.toInt()))} → $nextText'
              : nextText,
        ),
      );
    }
    return fields;
  }

  /// Cancellations: status transition only — the free-text reason is
  /// never surfaced.
  static List<AuditSummaryField> _cancellationSummary(String? newRaw) {
    final map = _decodeMap(newRaw);
    if (map == null) return const [];
    final previous = _stringValue(map, 'previousStatus');
    final next = _stringValue(map, 'newStatus');
    if (next == null) return const [];
    return [
      AuditSummaryField(
        labelKey: 'status',
        value: previous == null ? next : '$previous → $next',
      ),
    ];
  }

  /// Blocked restricted-medicine sale: `newValues` is a JSON array of
  /// `{id, name, status}`. Only the count and the distinct restriction
  /// statuses are shown — never medicine names or ids.
  static List<AuditSummaryField> _blockedSaleSummary(String? newRaw) {
    final decoded = _decode(newRaw);
    if (decoded is! List) return const [];
    final statuses = <String>[];
    for (final item in decoded) {
      if (item is Map) {
        final status = item['status'];
        if (status is String &&
            status.isNotEmpty &&
            !statuses.contains(status)) {
          statuses.add(status);
        }
      }
    }
    return [
      AuditSummaryField(
        labelKey: 'auditFieldItemCount',
        value: '${decoded.length}',
      ),
      if (statuses.isNotEmpty)
        AuditSummaryField(labelKey: 'status', value: statuses.join(', ')),
    ];
  }

  /// Database operations: strict key allowlist over operational
  /// metadata. File values are reduced to their basename so a stored
  /// absolute path can never reach the screen.
  static List<AuditSummaryField> _databaseSummary(String? newRaw) {
    final map = _decodeMap(newRaw);
    if (map == null) return const [];
    final fields = <AuditSummaryField>[];

    void addFile(String key, String labelKey) {
      final value = _stringValue(map, key);
      if (value != null) {
        fields.add(
          AuditSummaryField(labelKey: labelKey, value: _baseName(value)),
        );
      }
    }

    addFile('fileName', 'auditFieldFile');
    addFile('restoredFrom', 'auditFieldFile');
    addFile('candidate', 'auditFieldFile');
    addFile('safetyBackup', 'auditFieldSafetyBackup');

    final size = map['sizeBytes'] ?? map['candidateSizeBytes'];
    if (size is num) {
      fields.add(
        AuditSummaryField(
          labelKey: 'auditFieldSize',
          value: size.toInt().toString(),
        ),
      );
    }

    final version =
        map['sourceSchemaVersion'] ?? map['schemaVersion'] ?? map['userVersion'];
    if (version is num) {
      fields.add(
        AuditSummaryField(
          labelKey: 'auditFieldSchemaVersion',
          value: version.toInt().toString(),
        ),
      );
    }

    final stage = _stringValue(map, 'stage');
    if (stage != null) {
      fields.add(AuditSummaryField(labelKey: 'auditFieldStage', value: stage));
    }

    final rollback = map['rollbackSucceeded'];
    if (rollback is bool) {
      fields.add(
        AuditSummaryField(
          labelKey: 'auditFieldRollbackSucceeded',
          value: rollback.toString(),
        ),
      );
    }

    return fields;
  }

  /// User administration: target identity fields and role transitions.
  /// Credential-shaped keys are skipped unconditionally; the password
  /// actions store no payload at all and produce no fields.
  static List<AuditSummaryField> _userSummary(
    String action,
    String? oldRaw,
    String? newRaw,
  ) {
    if (action == 'user.role_changed') {
      final oldRole = _decodeMap(oldRaw)?['role'];
      final newRole = _decodeMap(newRaw)?['role'];
      if (newRole is! String || newRole.isEmpty) return const [];
      return [
        AuditSummaryField(
          labelKey: 'role',
          value: oldRole is String && oldRole.isNotEmpty
              ? '$oldRole → $newRole'
              : newRole,
        ),
      ];
    }
    final map = _decodeMap(newRaw);
    if (map == null) return const [];
    final fields = <AuditSummaryField>[];
    final name = _stringValue(map, 'name');
    if (name != null) {
      fields.add(AuditSummaryField(labelKey: 'auditFieldName', value: name));
    }
    final username = _stringValue(map, 'username');
    if (username != null) {
      fields.add(
        AuditSummaryField(labelKey: 'username', value: username),
      );
    }
    return fields;
  }

  /// Master data: entity name, and for updates the NAMES of fields
  /// whose stored old/new values differ. The writers store full
  /// old/new snapshots for `medicine.updated`, so the changed set is
  /// computed by comparison; values (prices included) never render.
  static List<AuditSummaryField> _masterDataSummary(
    String action,
    String? oldRaw,
    String? newRaw,
  ) {
    final newMap = _decodeMap(newRaw);
    if (newMap == null) return const [];
    final fields = <AuditSummaryField>[];
    final name = _stringValue(newMap, 'name');
    if (name != null) {
      fields.add(AuditSummaryField(labelKey: 'auditFieldName', value: name));
    }
    if (action.endsWith('.updated')) {
      final oldMap = _decodeMap(oldRaw) ?? const <String, Object?>{};
      final changed = <String>[];
      final keys = <String>[...newMap.keys, ...oldMap.keys];
      for (final key in keys) {
        if (key == 'name' || _isCredentialKey(key) || changed.contains(key)) {
          continue;
        }
        if (!_jsonEquals(oldMap[key], newMap[key])) changed.add(key);
      }
      if (changed.isNotEmpty) {
        fields.add(
          AuditSummaryField(
            labelKey: 'auditFieldChangedFields',
            value: changed.join(', '),
          ),
        );
      }
    }
    return fields;
  }

  static bool _jsonEquals(Object? a, Object? b) {
    if (a == b) return true;
    try {
      return jsonEncode(a) == jsonEncode(b);
    } on Object {
      return false;
    }
  }
}
