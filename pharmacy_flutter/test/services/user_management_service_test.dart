import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/auth_service.dart';
import 'package:pharmacy_flutter/services/user_management_service.dart';

void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late AuditDao auditDao;
  late AuthService authService;
  late UserManagementService userService;

  late User admin;
  late String pharmacyId;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    auditDao = AuditDao(db);
    authService = AuthService(authDao);
    userService = UserManagementService(db, authDao, auditDao);

    // The real setup flow seeds the pharmacy, both roles, and the first
    // administrator — the same state production starts from.
    admin = await authService.setupInitialPharmacy(
      pharmacyName: 'PharmaCare Test',
      adminName: 'Root Admin',
      adminUsername: 'admin',
      adminPassword: 'admin-pass',
    );
    pharmacyId = (await authDao.getPharmacy())!.id;
  });

  tearDown(() async {
    await db.close();
  });

  Future<List<AuditLog>> allAuditRows() async {
    final rows = await auditDao.getAll(pharmacyId, limit: 1000);
    return rows.map((r) => r.log).toList();
  }

  Future<List<AuditLog>> auditRowsFor(String action) async {
    return (await allAuditRows()).where((r) => r.action == action).toList();
  }

  Future<ManagedUser> createPharmacist({
    String username = 'siti',
    String password = 'siti-pass',
  }) {
    return userService.createUser(
      admin.id,
      name: 'Siti Apoteker',
      username: username,
      password: password,
      role: RoleName.pharmacist,
    );
  }

  group('create / list', () {
    test(
      'admin creates a pharmacist who can log in; listing reflects it',
      () async {
        final created = await createPharmacist(username: 'Siti');

        // Username is normalized exactly like the setup/login flow.
        expect(created.username, 'siti');
        expect(created.name, 'Siti Apoteker');
        expect(created.role, RoleName.pharmacist);
        expect(created.isActive, isTrue);
        expect(created.pharmacyId, pharmacyId);

        final loggedIn = await authService.login('siti', 'siti-pass');
        expect(loggedIn.id, created.id);

        final users = await userService.listUsers(admin.id);
        expect(users.map((u) => u.username), containsAll(['admin', 'siti']));
        // Sorted by display name: "Root Admin" < "Siti Apoteker".
        expect(users.first.username, 'admin');
      },
    );

    test(
      'creation is audited with actor and without credential material',
      () async {
        final created = await createPharmacist();
        final stored = await authDao.getUserById(created.id);

        final rows = await auditRowsFor('user.created');
        expect(rows, hasLength(1));
        expect(rows.single.actorId, admin.id);
        expect(rows.single.entityType, 'user');
        expect(rows.single.entityId, created.id);
        expect(rows.single.newValues, contains('siti'));
        // Neither the plaintext password nor the stored hash may appear in
        // ANY audit row's values.
        for (final row in await allAuditRows()) {
          expect(row.newValues ?? '', isNot(contains('siti-pass')));
          expect(row.oldValues ?? '', isNot(contains('siti-pass')));
          expect(row.newValues ?? '', isNot(contains(stored!.passwordHash)));
          expect(row.oldValues ?? '', isNot(contains(stored.passwordHash)));
        }
      },
    );

    test(
      'validation rejects short passwords and blank names/usernames',
      () async {
        await expectLater(
          userService.createUser(
            admin.id,
            name: 'Valid Name',
            username: 'shorty',
            password: '12345',
            role: RoleName.pharmacist,
          ),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          userService.createUser(
            admin.id,
            name: '   ',
            username: 'blankname',
            password: 'long-enough',
            role: RoleName.pharmacist,
          ),
          throwsA(isA<ValidationException>()),
        );
        await expectLater(
          userService.createUser(
            admin.id,
            name: 'Valid Name',
            username: '   ',
            password: 'long-enough',
            role: RoleName.pharmacist,
          ),
          throwsA(isA<ValidationException>()),
        );
        // Failed operations write no audit rows at all.
        expect(await allAuditRows(), isEmpty);
      },
    );

    test('creating a user with a missing role row fails cleanly', () async {
      // Remove the pharmacist role row in a pharmacy whose setup skipped
      // it — simulate by using a second bare database.
      final bareDb = AppDatabase(NativeDatabase.memory());
      addTearDown(bareDb.close);
      final bareAuthDao = AuthDao(bareDb);
      final bareService = UserManagementService(
        bareDb,
        bareAuthDao,
        AuditDao(bareDb),
      );
      await bareAuthDao.insertPharmacy(
        PharmaciesCompanion(
          id: drift.Value(pharmacyId),
          name: const drift.Value('Bare'),
        ),
      );
      final adminRole = await bareAuthDao.insertRole(
        RolesCompanion(
          id: drift.Value(UuidGenerator.v4()),
          name: const drift.Value(RoleName.admin),
        ),
      );
      await bareAuthDao.insertUser(
        UsersCompanion(
          id: drift.Value(admin.id),
          pharmacyId: drift.Value(pharmacyId),
          roleId: drift.Value(adminRole.id),
          name: const drift.Value('Bare Admin'),
          username: const drift.Value('bareadmin'),
          passwordHash: const drift.Value('hash'),
        ),
      );

      await expectLater(
        bareService.createUser(
          admin.id,
          name: 'No Role',
          username: 'norole',
          password: 'long-enough',
          role: RoleName.pharmacist,
        ),
        throwsA(isA<BusinessLogicException>()),
      );
    });
  });

  group('edit / role / activation', () {
    test('admin edits profile; login follows the new username', () async {
      final created = await createPharmacist();
      final updated = await userService.updateUserProfile(
        admin.id,
        created.id,
        name: 'Siti Rahma',
        username: 'siti.rahma',
      );
      expect(updated.name, 'Siti Rahma');
      expect(updated.username, 'siti.rahma');

      final loggedIn = await authService.login('siti.rahma', 'siti-pass');
      expect(loggedIn.id, created.id);

      final rows = await auditRowsFor('user.updated');
      expect(rows, hasLength(1));
      expect(rows.single.actorId, admin.id);
      expect(rows.single.oldValues, contains('siti'));
      expect(rows.single.newValues, contains('siti.rahma'));
    });

    test('admin promotes a pharmacist to admin, audited', () async {
      final created = await createPharmacist();
      final promoted = await userService.setUserRole(
        admin.id,
        created.id,
        RoleName.admin,
      );
      expect(promoted.role, RoleName.admin);

      final rows = await auditRowsFor('user.role_changed');
      expect(rows, hasLength(1));
      expect(rows.single.oldValues, contains('pharmacist'));
      expect(rows.single.newValues, contains('admin'));
    });

    test('deactivation blocks login; reactivation restores it', () async {
      final created = await createPharmacist();
      await authService.login('siti', 'siti-pass');

      final deactivated = await userService.setUserActive(
        admin.id,
        created.id,
        false,
      );
      expect(deactivated.isActive, isFalse);
      await expectLater(
        authService.login('siti', 'siti-pass'),
        throwsA(isA<AuthenticationException>()),
      );
      expect(await auditRowsFor('user.deactivated'), hasLength(1));

      final reactivated = await userService.setUserActive(
        admin.id,
        created.id,
        true,
      );
      expect(reactivated.isActive, isTrue);
      final loggedIn = await authService.login('siti', 'siti-pass');
      expect(loggedIn.id, created.id);
      expect(await auditRowsFor('user.activated'), hasLength(1));
    });

    test('admin resets a password; old fails, new works, audit has no '
        'values', () async {
      final created = await createPharmacist();
      await userService.resetPassword(admin.id, created.id, 'brand-new-1');

      await expectLater(
        authService.login('siti', 'siti-pass'),
        throwsA(isA<AuthenticationException>()),
      );
      final loggedIn = await authService.login('siti', 'brand-new-1');
      expect(loggedIn.id, created.id);

      final rows = await auditRowsFor('user.password_reset');
      expect(rows, hasLength(1));
      expect(rows.single.actorId, admin.id);
      expect(rows.single.entityId, created.id);
      expect(rows.single.oldValues, isNull);
      expect(rows.single.newValues, isNull);
    });
  });

  group('security rules', () {
    test('pharmacist is rejected from every management operation and '
        'nothing is audited', () async {
      final pharmacist = await createPharmacist();
      final auditCountBefore = (await allAuditRows()).length;

      await expectLater(
        userService.listUsers(pharmacist.id),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        userService.createUser(
          pharmacist.id,
          name: 'Eve',
          username: 'eve',
          password: 'eve-pass-1',
          role: RoleName.pharmacist,
        ),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        userService.updateUserProfile(
          pharmacist.id,
          admin.id,
          name: 'Hacked',
          username: 'hacked',
        ),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        userService.setUserRole(pharmacist.id, pharmacist.id, RoleName.admin),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        userService.setUserActive(pharmacist.id, admin.id, false),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        userService.resetPassword(pharmacist.id, admin.id, 'pwned-pass'),
        throwsA(isA<AuthorizationException>()),
      );

      expect((await allAuditRows()).length, auditCountBefore);
      // The admin account is untouched.
      final storedAdmin = await authDao.getUserById(admin.id);
      expect(storedAdmin!.name, 'Root Admin');
      expect(storedAdmin.isActive, isTrue);
    });

    test('a user cannot deactivate their own account', () async {
      final secondAdmin = await userService.createUser(
        admin.id,
        name: 'Second Admin',
        username: 'admin2',
        password: 'admin2-pass',
        role: RoleName.admin,
      );
      await expectLater(
        userService.setUserActive(secondAdmin.id, secondAdmin.id, false),
        throwsA(isA<BusinessLogicException>()),
      );
      await expectLater(
        userService.setUserActive(admin.id, admin.id, false),
        throwsA(isA<BusinessLogicException>()),
      );
    });

    test('a user cannot change their own role', () async {
      await expectLater(
        userService.setUserRole(admin.id, admin.id, RoleName.pharmacist),
        throwsA(isA<BusinessLogicException>()),
      );
    });

    test('the last active admin cannot be deactivated or demoted once '
        'they are the only one left', () async {
      // Two admins: the second can be deactivated and demoted while the
      // first remains active.
      final secondAdmin = await userService.createUser(
        admin.id,
        name: 'Second Admin',
        username: 'admin2',
        password: 'admin2-pass',
        role: RoleName.admin,
      );
      final demoted = await userService.setUserRole(
        admin.id,
        secondAdmin.id,
        RoleName.pharmacist,
      );
      expect(demoted.role, RoleName.pharmacist);

      // Now `admin` is the ONLY active admin. Even a well-formed attempt
      // by that admin against themselves is refused (self + last-admin
      // protections), and no other actor can remove them either:
      // the demoted user is now a pharmacist and fails authorization.
      await expectLater(
        userService.setUserActive(admin.id, admin.id, false),
        throwsA(isA<BusinessLogicException>()),
      );
      await expectLater(
        userService.setUserRole(admin.id, admin.id, RoleName.pharmacist),
        throwsA(isA<BusinessLogicException>()),
      );
      await expectLater(
        userService.setUserActive(secondAdmin.id, admin.id, false),
        throwsA(isA<AuthorizationException>()),
      );

      final storedAdmin = await authDao.getUserById(admin.id);
      expect(storedAdmin!.isActive, isTrue);
    });

    test('duplicate usernames are rejected on create and edit, without '
        'audit rows', () async {
      await createPharmacist();
      final other = await userService.createUser(
        admin.id,
        name: 'Other User',
        username: 'other',
        password: 'other-pass',
        role: RoleName.pharmacist,
      );
      final auditCountBefore = (await allAuditRows()).length;

      await expectLater(
        createPharmacist(username: 'SITI'),
        throwsA(isA<ValidationException>()),
      );
      await expectLater(
        userService.updateUserProfile(
          admin.id,
          other.id,
          name: 'Other User',
          username: 'siti',
        ),
        throwsA(isA<ValidationException>()),
      );

      expect((await allAuditRows()).length, auditCountBefore);
    });

    test('targets outside the actor pharmacy are not found', () async {
      // A second pharmacy with its own user, invisible to our admin.
      final pharmacy2Id = UuidGenerator.v4();
      await authDao.insertPharmacy(
        PharmaciesCompanion(
          id: drift.Value(pharmacy2Id),
          name: const drift.Value('Other Pharmacy'),
        ),
      );
      final adminRole = await authDao.getRoleByName(RoleName.admin);
      final foreignUser = await authDao.insertUser(
        UsersCompanion(
          id: drift.Value(UuidGenerator.v4()),
          pharmacyId: drift.Value(pharmacy2Id),
          roleId: drift.Value(adminRole!.id),
          name: const drift.Value('Foreign Admin'),
          username: const drift.Value('foreign'),
          passwordHash: const drift.Value('hash'),
        ),
      );

      await expectLater(
        userService.updateUserProfile(
          admin.id,
          foreignUser.id,
          name: 'Nope',
          username: 'nope',
        ),
        throwsA(isA<NotFoundException>()),
      );
      await expectLater(
        userService.setUserActive(admin.id, foreignUser.id, false),
        throwsA(isA<NotFoundException>()),
      );
      await expectLater(
        userService.setUserRole(admin.id, foreignUser.id, RoleName.pharmacist),
        throwsA(isA<NotFoundException>()),
      );
      await expectLater(
        userService.resetPassword(admin.id, foreignUser.id, 'whatever-1'),
        throwsA(isA<NotFoundException>()),
      );

      // Listing never leaks the other pharmacy's users.
      final users = await userService.listUsers(admin.id);
      expect(users.map((u) => u.id), isNot(contains(foreignUser.id)));
    });
  });

  group('self-service password change', () {
    test('wrong current password is rejected; correct one works and the '
        'new password logs in', () async {
      final pharmacist = await createPharmacist();

      await expectLater(
        userService.changePassword(
          pharmacist.id,
          'not-the-password',
          'second-pass',
        ),
        throwsA(isA<AuthenticationException>()),
      );
      expect(await auditRowsFor('user.password_changed'), isEmpty);

      await userService.changePassword(
        pharmacist.id,
        'siti-pass',
        'second-pass',
      );

      await expectLater(
        authService.login('siti', 'siti-pass'),
        throwsA(isA<AuthenticationException>()),
      );
      final loggedIn = await authService.login('siti', 'second-pass');
      expect(loggedIn.id, pharmacist.id);

      final rows = await auditRowsFor('user.password_changed');
      expect(rows, hasLength(1));
      expect(rows.single.actorId, pharmacist.id);
      expect(rows.single.oldValues, isNull);
      expect(rows.single.newValues, isNull);
    });

    test('short new password is rejected for self-service change', () async {
      final pharmacist = await createPharmacist();
      await expectLater(
        userService.changePassword(pharmacist.id, 'siti-pass', '12345'),
        throwsA(isA<ValidationException>()),
      );
    });

    test('inactive users cannot change their password', () async {
      final pharmacist = await createPharmacist();
      await userService.setUserActive(admin.id, pharmacist.id, false);
      await expectLater(
        userService.changePassword(pharmacist.id, 'siti-pass', 'second-pass'),
        throwsA(isA<AuthenticationException>()),
      );
    });
  });
}
