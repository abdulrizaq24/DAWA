import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/audit_log_service.dart';

/// Phase E5, brief §4: payload-display safety. Every test seeds a row
/// whose payload carries SENTINEL sensitive values, formats it through
/// [AuditPayloadFormatter] (the exact code the viewer uses), and
/// asserts the sentinels appear NOWHERE in the resulting DTO — plus
/// positive assertions that the safe context the policy allows DOES
/// survive.
void main() {
  late AppDatabase db;
  late AuditDao dao;

  const pharmacyId = 'ph-safety';
  const actorId = 'user-actor';
  var rowSeq = 0;

  /// Flattens everything a DTO could render into one string so a
  /// sentinel assertion covers every field at once.
  String dtoText(AuditLogEntryView view) {
    final buffer = StringBuffer()
      ..write(view.action)
      ..write('|')
      ..write(view.actionLabelKey)
      ..write('|')
      ..write(view.entityType)
      ..write('|')
      ..write(view.actorName ?? '')
      ..write('|')
      ..write(view.id);
    for (final field in view.summary) {
      buffer
        ..write('|')
        ..write(field.labelKey)
        ..write('=')
        ..write(field.value);
    }
    return buffer.toString();
  }

  Future<AuditLogEntryView> formatRow({
    required String action,
    String entityType = 'user',
    Map<String, Object?>? oldValues,
    Object? newValues,
    String? rawNewValues,
    String? rawOldValues,
  }) async {
    rowSeq++;
    final id = 'row-$rowSeq';
    await dao.insert(
      AuditLogsCompanion(
        id: drift.Value(id),
        pharmacyId: const drift.Value(pharmacyId),
        actorId: const drift.Value(actorId),
        action: drift.Value(action),
        entityType: drift.Value(entityType),
        oldValues: drift.Value(
          rawOldValues ??
              (oldValues == null ? null : jsonEncode(oldValues)),
        ),
        newValues: drift.Value(
          rawNewValues ?? (newValues == null ? null : jsonEncode(newValues)),
        ),
        createdAt: drift.Value(1000 + rowSeq),
      ),
    );
    final rows = await dao.getAll(pharmacyId, limit: 1000);
    final row = rows.firstWhere((r) => r.log.id == id);
    return AuditPayloadFormatter.toView(row);
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = AuditDao(db);
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('Safety Pharmacy'),
          ),
        );
    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-admin'),
            name: drift.Value(RoleName.admin),
          ),
        );
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value(actorId),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-admin'),
            name: drift.Value('Actor Name'),
            username: drift.Value('actor'),
            passwordHash: drift.Value('hash'),
          ),
        );
  });

  tearDown(() async {
    await db.close();
  });

  group('patient.* — no payload fields at all', () {
    test('patient.created exposes no name, DOB, or patient number', () async {
      final view = await formatRow(
        action: 'patient.created',
        entityType: 'patient',
        newValues: {
          'patientNumber': 'SentinelPatientNumber',
          'firstName': 'SentinelPatientName',
          'lastName': 'SentinelLastName',
        },
      );
      expect(view.summary, isEmpty);
      final text = dtoText(view);
      expect(text, isNot(contains('SentinelPatientNumber')));
      expect(text, isNot(contains('SentinelPatientName')));
      expect(text, isNot(contains('SentinelLastName')));
    });

    test('patient.updated exposes no field values or changed names', () async {
      final view = await formatRow(
        action: 'patient.updated',
        entityType: 'patient',
        oldValues: {'firstName': 'Old', 'dateOfBirth': 'SentinelDobOld'},
        newValues: {
          'firstName': 'SentinelFirstName',
          'dateOfBirth': 'SentinelDob',
          'changedFields': ['phone', 'address'],
        },
      );
      expect(view.summary, isEmpty);
      final text = dtoText(view);
      expect(text, isNot(contains('SentinelFirstName')));
      expect(text, isNot(contains('SentinelDob')));
    });
  });

  group('pharmacy.settings_updated — field names only', () {
    test('phone/email/license VALUES never appear; names do', () async {
      final view = await formatRow(
        action: 'pharmacy.settings_updated',
        entityType: 'pharmacy',
        newValues: {
          'phone': {'old': 'SentinelPhoneOld', 'new': 'SentinelPhone'},
          'email': {'old': 'old@example.com', 'new': 'SentinelEmail'},
          'licenseNumber': {'old': 'L-0', 'new': 'SentinelLicense'},
          'currency': {'old': 'SDG', 'new': 'USD'},
        },
      );
      expect(view.summary, hasLength(1));
      expect(view.summary.single.labelKey, 'auditFieldChangedFields');
      expect(view.summary.single.value, contains('phone'));
      expect(view.summary.single.value, contains('email'));
      expect(view.summary.single.value, contains('licenseNumber'));
      expect(view.summary.single.value, contains('currency'));
      final text = dtoText(view);
      expect(text, isNot(contains('SentinelPhone')));
      expect(text, isNot(contains('SentinelEmail')));
      expect(text, isNot(contains('SentinelLicense')));
    });

    test('a credential-shaped field NAME is filtered out too', () async {
      final view = await formatRow(
        action: 'pharmacy.settings_updated',
        entityType: 'pharmacy',
        newValues: {
          'passwordHash': {'old': 'a', 'new': 'b'},
          'timezone': {'old': 'UTC', 'new': 'Africa/Khartoum'},
        },
      );
      expect(view.summary.single.value, 'timezone');
    });
  });

  group('cancellations — status only, never the reason', () {
    test('prescription.cancelled hides the free-text reason', () async {
      final view = await formatRow(
        action: 'prescription.cancelled',
        entityType: 'prescription',
        newValues: {
          'previousStatus': 'pending',
          'newStatus': 'cancelled',
          'reason': 'SentinelReasonText',
        },
      );
      expect(view.summary, hasLength(1));
      expect(view.summary.single.labelKey, 'status');
      expect(view.summary.single.value, 'pending → cancelled');
      expect(dtoText(view), isNot(contains('SentinelReasonText')));
    });

    test('purchase_order.cancelled hides the free-text reason', () async {
      final view = await formatRow(
        action: 'purchase_order.cancelled',
        entityType: 'purchase_order',
        newValues: {
          'previousStatus': 'partiallyReceived',
          'newStatus': 'partiallyReceivedAndCancelled',
          'reason': 'SentinelPoReason',
        },
      );
      expect(
        view.summary.single.value,
        'partiallyReceived → partiallyReceivedAndCancelled',
      );
      expect(dtoText(view), isNot(contains('SentinelPoReason')));
    });
  });

  group('batch.expiry_corrected — dates only, never the reason', () {
    test('shows medicine reference and the expiry transition', () async {
      final view = await formatRow(
        action: 'batch.expiry_corrected',
        entityType: 'batch',
        newValues: {
          'medicineId': 'med-123',
          'previousExpiryDate': '2026-01-31',
          'newExpiryDate': '2027-06-30',
          'reason': 'SentinelCorrectionReason',
        },
      );
      final byLabel = {for (final f in view.summary) f.labelKey: f.value};
      expect(byLabel['auditFieldMedicineId'], 'med-123');
      expect(byLabel['auditFieldExpiryDate'], '2026-01-31 → 2027-06-30');
      expect(dtoText(view), isNot(contains('SentinelCorrectionReason')));
    });

    test('malformed payloads fail safely to an empty summary', () async {
      final garbage = await formatRow(
        action: 'batch.expiry_corrected',
        entityType: 'batch',
        rawNewValues: 'not-json{{{',
      );
      expect(garbage.summary, isEmpty);

      final wrongTypes = await formatRow(
        action: 'batch.expiry_corrected',
        entityType: 'batch',
        newValues: {
          'medicineId': 42,
          'previousExpiryDate': true,
          'newExpiryDate': null,
          'reason': 'SentinelCorrectionReason',
        },
      );
      expect(wrongTypes.summary, isEmpty);
      expect(dtoText(wrongTypes), isNot(contains('SentinelCorrectionReason')));
    });

    test('missing previous date renders the new date alone', () async {
      final view = await formatRow(
        action: 'batch.expiry_corrected',
        entityType: 'batch',
        newValues: {'newExpiryDate': '2027-06-30'},
      );
      expect(view.summary, hasLength(1));
      expect(view.summary.single.labelKey, 'auditFieldExpiryDate');
      expect(view.summary.single.value, '2027-06-30');
    });
  });

  group('sale.restricted_medicine_blocked — count and statuses only', () {
    test('JSON array payload: no medicine names or ids', () async {
      final view = await formatRow(
        action: 'sale.restricted_medicine_blocked',
        entityType: 'medicine',
        newValues: [
          {'id': 'SentinelMedId', 'name': 'SentinelMedicine', 'status': 'controlled'},
          {'id': 'id-2', 'name': 'Other Medicine', 'status': 'prescription'},
          {'id': 'id-3', 'name': 'Third Medicine', 'status': 'controlled'},
        ],
      );
      final byLabel = {
        for (final f in view.summary) f.labelKey: f.value,
      };
      expect(byLabel['auditFieldItemCount'], '3');
      expect(byLabel['status'], 'controlled, prescription');
      final text = dtoText(view);
      expect(text, isNot(contains('SentinelMedicine')));
      expect(text, isNot(contains('SentinelMedId')));
      expect(text, isNot(contains('Other Medicine')));
    });
  });

  group('user.* — identity and role only, credential-proof', () {
    test('user.created shows name/username, planted hash never appears', () async {
      final view = await formatRow(
        action: 'user.created',
        newValues: {
          'name': 'Target Person',
          'username': 'target.user',
          'role': 'admin',
          'isActive': true,
          'passwordHash': 'SentinelHashValue',
        },
      );
      final byLabel = {for (final f in view.summary) f.labelKey: f.value};
      expect(byLabel['auditFieldName'], 'Target Person');
      expect(byLabel['username'], 'target.user');
      final text = dtoText(view);
      expect(text, isNot(contains('SentinelHashValue')));
      expect(text, isNot(contains('passwordHash')));
    });

    test('user.role_changed shows the role transition', () async {
      final view = await formatRow(
        action: 'user.role_changed',
        oldValues: {'role': 'pharmacist'},
        newValues: {'role': 'admin'},
      );
      expect(view.summary.single.labelKey, 'role');
      expect(view.summary.single.value, 'pharmacist → admin');
    });

    test('password actions have empty payloads and empty summaries', () async {
      for (final action in ['user.password_reset', 'user.password_changed']) {
        final view = await formatRow(action: action);
        expect(view.summary, isEmpty, reason: action);
      }
    });
  });

  group('database.* — operational metadata allowlist', () {
    test('backup_created shows the basename and size, never a full path', () async {
      final view = await formatRow(
        action: 'database.backup_created',
        entityType: 'database_backup',
        newValues: {
          'fileName': '/home/user/secret-dir/pharmacy-backup.db',
          'sizeBytes': 12345,
          'trigger': 'manual',
          'integrity': 'ok',
        },
      );
      final byLabel = {for (final f in view.summary) f.labelKey: f.value};
      expect(byLabel['auditFieldFile'], 'pharmacy-backup.db');
      expect(byLabel['auditFieldSize'], '12345');
      final text = dtoText(view);
      expect(text, isNot(contains('/home/user')));
      expect(text, isNot(contains('secret-dir')));
    });

    test('restore_failed shows stage, basename, and rollback flag', () async {
      final view = await formatRow(
        action: 'database.restore_failed',
        entityType: 'database_backup',
        newValues: {
          'stage': 'swap',
          'candidate': r'C:\Users\Someone\candidate.db',
          'rollbackSucceeded': false,
        },
      );
      final byLabel = {for (final f in view.summary) f.labelKey: f.value};
      expect(byLabel['auditFieldStage'], 'swap');
      expect(byLabel['auditFieldFile'], 'candidate.db');
      expect(byLabel['auditFieldRollbackSucceeded'], 'false');
      expect(dtoText(view), isNot(contains('Someone')));
    });

    test('restore_started shows candidate, size, and source version', () async {
      final view = await formatRow(
        action: 'database.restore_started',
        entityType: 'database_backup',
        newValues: {
          'candidate': 'v2-backup.db',
          'candidateSizeBytes': 777,
          'sourceSchemaVersion': 2,
          'migratedInIsolation': true,
        },
      );
      final byLabel = {for (final f in view.summary) f.labelKey: f.value};
      expect(byLabel['auditFieldFile'], 'v2-backup.db');
      expect(byLabel['auditFieldSize'], '777');
      expect(byLabel['auditFieldSchemaVersion'], '2');
    });
  });

  group('master data — name and changed field NAMES only', () {
    test('medicine.updated never shows values (prices included)', () async {
      final view = await formatRow(
        action: 'medicine.updated',
        entityType: 'medicine',
        oldValues: {
          'name': 'SentinelMedName',
          'categoryId': 'cat-1',
          'prescriptionStatus': 'otc',
          'sellingPrice': 111,
          'reorderLevel': 5,
        },
        newValues: {
          'name': 'SentinelMedName',
          'categoryId': 'cat-1',
          'prescriptionStatus': 'otc',
          'sellingPrice': 999,
          'reorderLevel': 5,
        },
      );
      final byLabel = {for (final f in view.summary) f.labelKey: f.value};
      expect(byLabel['auditFieldChangedFields'], 'sellingPrice');
      final text = dtoText(view);
      expect(text, isNot(contains('999')));
      expect(text, isNot(contains('111')));
    });

    test('a credential-shaped changed key is filtered from the names', () async {
      final view = await formatRow(
        action: 'medicine.updated',
        entityType: 'medicine',
        oldValues: {'name': 'Med', 'apiToken': 'SentinelTokenA'},
        newValues: {'name': 'Med', 'apiToken': 'SentinelTokenB'},
      );
      // Only the name field survives; the token key name is dropped.
      expect(view.summary.map((f) => f.labelKey), ['auditFieldName']);
      final text = dtoText(view);
      expect(text, isNot(contains('apiToken')));
      expect(text, isNot(contains('SentinelToken')));
    });

    test('category.updated shows the new name only', () async {
      final view = await formatRow(
        action: 'category.updated',
        entityType: 'category',
        oldValues: {'name': 'Old Category'},
        newValues: {'name': 'New Category'},
      );
      expect(view.summary, hasLength(1));
      expect(view.summary.single.value, 'New Category');
    });
  });

  group('defensive parsing — nothing throws, everything degrades', () {
    test('malformed JSON yields the generic empty summary', () async {
      final view = await formatRow(
        action: 'user.created',
        rawNewValues: '{broken json',
      );
      expect(view.summary, isEmpty);
      expect(view.action, 'user.created');
    });

    test('a JSON array where an object is expected is generic', () async {
      final view = await formatRow(
        action: 'user.created',
        rawNewValues: '[{"name":"Nope"}]',
      );
      expect(view.summary, isEmpty);
      expect(dtoText(view), isNot(contains('Nope')));
    });

    test('a JSON object where an array is expected is generic', () async {
      final view = await formatRow(
        action: 'sale.restricted_medicine_blocked',
        entityType: 'medicine',
        rawNewValues: '{"name":"SentinelObjectMed","status":"controlled"}',
      );
      expect(view.summary, isEmpty);
      expect(dtoText(view), isNot(contains('SentinelObjectMed')));
    });

    test('scalar and null payloads are generic', () async {
      final scalar = await formatRow(
        action: 'pharmacy.settings_updated',
        entityType: 'pharmacy',
        rawNewValues: '"just a string"',
      );
      expect(scalar.summary, isEmpty);

      final nullPayload = await formatRow(action: 'database.backup_created');
      expect(nullPayload.summary, isEmpty);
    });

    test('unknown actions use the safe generic fallback', () async {
      final view = await formatRow(
        action: 'legacy.unknown',
        entityType: 'legacy',
        newValues: {'anything': 'SentinelLegacyValue'},
      );
      expect(view.summary, isEmpty);
      expect(view.actionLabelKey, 'auditAction.legacy.unknown');
      expect(dtoText(view), isNot(contains('SentinelLegacyValue')));
    });

    test('the ipAddress/userAgent columns are never part of the DTO', () async {
      // Nothing writes these columns; the DTO has no field for them
      // by construction. Seed them anyway (a hypothetical legacy row)
      // and assert the values cannot leak through any DTO field.
      final id = 'row-ip-${UuidGenerator.v4()}';
      await dao.insert(
        AuditLogsCompanion(
          id: drift.Value(id),
          pharmacyId: const drift.Value(pharmacyId),
          actorId: const drift.Value(actorId),
          action: const drift.Value('user.created'),
          entityType: const drift.Value('user'),
          ipAddress: const drift.Value('SentinelIpAddress'),
          userAgent: const drift.Value('SentinelUserAgent'),
          newValues: const drift.Value('{"name":"N","username":"u"}'),
          createdAt: const drift.Value(9999),
        ),
      );
      final rows = await dao.getAll(pharmacyId, limit: 1000);
      final view = AuditPayloadFormatter.toView(
        rows.firstWhere((r) => r.log.id == id),
      );
      final text = dtoText(view);
      expect(text, isNot(contains('SentinelIpAddress')));
      expect(text, isNot(contains('SentinelUserAgent')));
    });
  });
}
