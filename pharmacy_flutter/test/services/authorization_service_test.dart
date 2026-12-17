import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';

void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late AuthorizationService authz;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final inactiveId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    authz = AuthorizationService(authDao);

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
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(inactiveId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(pharmacistRole.id),
        name: const drift.Value('Inactive Pharmacist'),
        username: const drift.Value('inactive'),
        passwordHash: const drift.Value('hash'),
        isActive: const drift.Value(false),
      ),
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('permission matrix (roleCan)', () {
    // The full milestone matrix. Every cell is asserted.
    const expected = <Permission, Map<RoleName, bool>>{
      Permission.manageUsers: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
      Permission.adjustStock: {RoleName.admin: true, RoleName.pharmacist: true},
      Permission.createPurchaseOrder: {
        RoleName.admin: true,
        RoleName.pharmacist: true,
      },
      Permission.receiveGoods: {
        RoleName.admin: true,
        RoleName.pharmacist: true,
      },
      Permission.dispensePrescription: {
        RoleName.admin: true,
        RoleName.pharmacist: true,
      },
      Permission.posSale: {RoleName.admin: true, RoleName.pharmacist: true},
      Permission.viewExportReports: {
        RoleName.admin: true,
        RoleName.pharmacist: true,
      },
      Permission.cancelPrescription: {
        RoleName.admin: true,
        RoleName.pharmacist: true,
      },
      Permission.cancelPurchaseOrder: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
      Permission.createBackup: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
      Permission.manageMasterData: {
        RoleName.admin: true,
        RoleName.pharmacist: true,
      },
      Permission.restoreBackup: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
      Permission.manageSettings: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
      Permission.managePatients: {
        RoleName.admin: true,
        RoleName.pharmacist: true,
      },
      Permission.viewAuditLog: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
      Permission.correctBatchExpiry: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
      Permission.importBatches: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
      // Automatic Selling Price: Admin-only, like the other
      // price/inventory integrity powers.
      Permission.overrideMedicinePrice: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
      // Feature B (comprehensive brief): the operational data reset
      // is destructive, so Admin-only like the other integrity
      // powers. Permission count 18 → 19.
      Permission.resetPharmacyData: {
        RoleName.admin: true,
        RoleName.pharmacist: false,
      },
    };

    test('every cell of the matrix matches the milestone specification', () {
      expect(expected.keys.toSet(), Permission.values.toSet());
      for (final permission in Permission.values) {
        for (final role in RoleName.values) {
          expect(
            AuthorizationService.roleCan(role, permission),
            expected[permission]![role],
            reason: 'roleCan($role, $permission)',
          );
        }
      }
    });
  });

  group('resolveActor', () {
    test('resolves an active admin with its role', () async {
      final actor = await authz.resolveActor(adminId);
      expect(actor.user.id, adminId);
      expect(actor.role, RoleName.admin);
    });

    test('resolves an active pharmacist with its role', () async {
      final actor = await authz.resolveActor(pharmacistId);
      expect(actor.user.id, pharmacistId);
      expect(actor.role, RoleName.pharmacist);
    });

    test('rejects an unknown actor id', () async {
      await expectLater(
        authz.resolveActor('no-such-user'),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('rejects an inactive user', () async {
      await expectLater(
        authz.resolveActor(inactiveId),
        throwsA(isA<AuthorizationException>()),
      );
    });
  });

  group('requirePermission', () {
    test('allows admin to manage users', () async {
      final actor = await authz.requirePermission(
        adminId,
        Permission.manageUsers,
      );
      expect(actor.role, RoleName.admin);
    });

    test('rejects pharmacist from managing users', () async {
      await expectLater(
        authz.requirePermission(pharmacistId, Permission.manageUsers),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('rejects pharmacist from cancelling purchase orders', () async {
      await expectLater(
        authz.requirePermission(pharmacistId, Permission.cancelPurchaseOrder),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('rejects pharmacist from correcting batch expiry', () async {
      await expectLater(
        authz.requirePermission(pharmacistId, Permission.correctBatchExpiry),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('rejects pharmacist from importing batches (BD-16)', () async {
      await expectLater(
        authz.requirePermission(pharmacistId, Permission.importBatches),
        throwsA(isA<AuthorizationException>()),
      );
    });

    test('rejects pharmacist from resetting pharmacy data (Feature B)',
        () async {
      await expectLater(
        authz.requirePermission(pharmacistId, Permission.resetPharmacyData),
        throwsA(isA<AuthorizationException>()),
      );
      final actor = await authz.requirePermission(
        adminId,
        Permission.resetPharmacyData,
      );
      expect(actor.role, RoleName.admin);
    });

    test('allows pharmacist operational permissions', () async {
      for (final permission in [
        Permission.adjustStock,
        Permission.createPurchaseOrder,
        Permission.receiveGoods,
        Permission.dispensePrescription,
        Permission.posSale,
        Permission.viewExportReports,
        Permission.cancelPrescription,
      ]) {
        final actor = await authz.requirePermission(pharmacistId, permission);
        expect(actor.role, RoleName.pharmacist, reason: '$permission');
      }
    });

    test('rejects unknown and inactive actors for any permission', () async {
      await expectLater(
        authz.requirePermission('no-such-user', Permission.posSale),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        authz.requirePermission(inactiveId, Permission.posSale),
        throwsA(isA<AuthorizationException>()),
      );
    });
  });
}
