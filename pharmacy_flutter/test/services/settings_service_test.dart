import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/settings_service.dart';

/// Completion Phase B: pharmacy settings — Admin-only mutation with
/// in-transaction audit of ONLY the changed fields, read access for
/// any active user, and validation of email/phone/timezone/currency
/// against the curated rules. Every Phase B field maps to an
/// original `pharmacies` column; the markup field added by the
/// Automatic Selling Price milestone maps to the Schema V4 column
/// and is covered by `pricing_service_test.dart`.
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late SettingsService service;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final inactiveId = UuidGenerator.v4();

  const baseInput = PharmacySettingsInput(name: 'Settings Pharmacy');

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    service = SettingsService(
      db,
      authDao,
      AuditDao(db),
      AuthorizationService(authDao),
    );

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Settings Pharmacy'),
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
    Future<void> seedUser(
      String id,
      String username,
      Role role, {
      bool active = true,
    }) => authDao.insertUser(
      UsersCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(role.id),
        name: drift.Value(username),
        username: drift.Value(username),
        passwordHash: const drift.Value('hash'),
        isActive: drift.Value(active),
      ),
    );
    await seedUser(adminId, 'admin', adminRole);
    await seedUser(pharmacistId, 'pharmacist', pharmacistRole);
    await seedUser(inactiveId, 'inactive', pharmacistRole, active: false);
  });

  tearDown(() async {
    await db.close();
  });

  Future<List<AuditLog>> settingsAudits() =>
      (db.select(db.auditLogs)
            ..where((t) => t.action.equals('pharmacy.settings_updated')))
          .get();

  group('updatePharmacy (admin)', () {
    test(
      'persists fields and audits ONLY the changed fields with old/new',
      () async {
        final updated = await service.updatePharmacy(
          adminId,
          const PharmacySettingsInput(
            name: 'New Name Pharmacy',
            phone: '+249 123 4567',
            email: 'info@pharmacy.example',
            currency: 'USD',
            timezone: 'Africa/Cairo',
          ),
        );

        expect(updated.name, 'New Name Pharmacy');
        expect(updated.phone, '+249 123 4567');
        expect(updated.email, 'info@pharmacy.example');
        expect(updated.currency, 'USD');
        expect(updated.timezone, 'Africa/Cairo');
        // Untouched columns keep their schema defaults.
        expect(updated.country, 'Sudan');
        expect(updated.licenseNumber, isNull);

        final stored = await authDao.getPharmacy();
        expect(stored!.name, 'New Name Pharmacy');
        expect(stored.currency, 'USD');
        expect(stored.timezone, 'Africa/Cairo');

        final rows = await settingsAudits();
        expect(rows, hasLength(1));
        final audit = rows.single;
        expect(audit.actorId, adminId);
        expect(audit.entityType, 'pharmacy');
        expect(audit.entityId, pharmacyId);
        final changes =
            jsonDecode(audit.newValues!) as Map<String, dynamic>;
        expect(
          changes.keys.toSet(),
          {'name', 'phone', 'email', 'currency', 'timezone'},
        );
        expect(changes['name'], {
          'old': 'Settings Pharmacy',
          'new': 'New Name Pharmacy',
        });
        expect(changes['currency'], {'old': 'SDG', 'new': 'USD'});
        expect(changes['timezone'], {'old': null, 'new': 'Africa/Cairo'});
        expect(changes['phone'], {'old': null, 'new': '+249 123 4567'});
      },
    );

    test('a valid non-default timezone persists', () async {
      final updated = await service.updatePharmacy(
        adminId,
        const PharmacySettingsInput(
          name: 'Settings Pharmacy',
          timezone: 'Asia/Tokyo',
        ),
      );
      expect(updated.timezone, 'Asia/Tokyo');
      expect((await authDao.getPharmacy())!.timezone, 'Asia/Tokyo');
    });

    test(
      'lowercase currency input is normalized to the stored code',
      () async {
        final updated = await service.updatePharmacy(
          adminId,
          const PharmacySettingsInput(
            name: 'Settings Pharmacy',
            currency: 'eur',
          ),
        );
        expect(updated.currency, 'EUR');
      },
    );

    test(
      'clearing an optional field stores null and audits the change',
      () async {
        await service.updatePharmacy(
          adminId,
          const PharmacySettingsInput(
            name: 'Settings Pharmacy',
            licenseNumber: 'LIC-123',
          ),
        );
        final updated = await service.updatePharmacy(
          adminId,
          const PharmacySettingsInput(
            name: 'Settings Pharmacy',
            licenseNumber: '',
          ),
        );
        expect(updated.licenseNumber, isNull);
        final rows = await settingsAudits();
        expect(rows, hasLength(2));
        final changes =
            jsonDecode(rows.last.newValues!) as Map<String, dynamic>;
        expect(changes, {
          'licenseNumber': {'old': 'LIC-123', 'new': null},
        });
      },
    );

    test('a no-op save writes nothing and audits nothing', () async {
      final updated = await service.updatePharmacy(adminId, baseInput);
      expect(updated.name, 'Settings Pharmacy');
      expect(await settingsAudits(), isEmpty);
    });
  });

  group('validation (atomic: failure changes nothing, audits nothing)', () {
    test('invalid email rejects the whole update', () async {
      await expectLater(
        service.updatePharmacy(
          adminId,
          const PharmacySettingsInput(
            name: 'Renamed Pharmacy',
            email: 'not-an-email',
          ),
        ),
        throwsA(isA<ValidationException>()),
      );
      expect((await authDao.getPharmacy())!.name, 'Settings Pharmacy');
      expect(await settingsAudits(), isEmpty);
    });

    test('blank name is rejected', () async {
      await expectLater(
        service.updatePharmacy(
          adminId,
          const PharmacySettingsInput(name: '   '),
        ),
        throwsA(isA<ValidationException>()),
      );
      expect(await settingsAudits(), isEmpty);
    });

    test('invalid phone is rejected', () async {
      await expectLater(
        service.updatePharmacy(
          adminId,
          const PharmacySettingsInput(
            name: 'Settings Pharmacy',
            phone: 'call-me!',
          ),
        ),
        throwsA(isA<ValidationException>()),
      );
    });

    test('a currency outside the curated ISO set is rejected', () async {
      await expectLater(
        service.updatePharmacy(
          adminId,
          const PharmacySettingsInput(
            name: 'Settings Pharmacy',
            currency: 'XXX',
          ),
        ),
        throwsA(isA<ValidationException>()),
      );
      expect((await authDao.getPharmacy())!.currency, 'SDG');
    });

    test('an unknown IANA timezone is rejected', () async {
      await expectLater(
        service.updatePharmacy(
          adminId,
          const PharmacySettingsInput(
            name: 'Settings Pharmacy',
            timezone: 'Mars/Olympus',
          ),
        ),
        throwsA(isA<BusinessLogicException>()),
      );
      expect((await authDao.getPharmacy())!.timezone, isNull);
      expect(await settingsAudits(), isEmpty);
    });
  });

  group('authorization', () {
    test('pharmacist update is rejected and changes nothing', () async {
      await expectLater(
        service.updatePharmacy(
          pharmacistId,
          const PharmacySettingsInput(name: 'Hijacked Name'),
        ),
        throwsA(isA<AuthorizationException>()),
      );
      expect((await authDao.getPharmacy())!.name, 'Settings Pharmacy');
      expect(await settingsAudits(), isEmpty);
    });

    test('pharmacist may READ the configuration', () async {
      final config = await service.getConfiguration(pharmacistId);
      expect(config.id, pharmacyId);
      expect(config.name, 'Settings Pharmacy');
      expect(config.currency, 'SDG');
      expect(config.country, 'Sudan');
      expect(config.timezone, isNull);
    });

    test('admin may read the configuration', () async {
      final config = await service.getConfiguration(adminId);
      expect(config.name, 'Settings Pharmacy');
    });

    test('unknown actor is rejected for read and update', () async {
      final unknown = UuidGenerator.v4();
      await expectLater(
        service.getConfiguration(unknown),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        service.updatePharmacy(unknown, baseInput),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('inactive actor is rejected for read and update', () async {
      await expectLater(
        service.getConfiguration(inactiveId),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        service.updatePharmacy(inactiveId, baseInput),
        throwsA(isA<AuthorizationException>()),
      );
    });
  });
}
