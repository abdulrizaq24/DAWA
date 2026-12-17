import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_defaults.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/auth_service.dart';

void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late AuthService authService;

  setUp(() {
    // A completely fresh V2 database, created by Drift onCreate only.
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    authService = AuthService(authDao);
  });

  tearDown(() async {
    await db.close();
  });

  test('fresh V2 database requires setup and holds no pharmacy', () async {
    expect(await authService.isSetupRequired(), isTrue);
    expect(await authDao.getPharmacy(), isNull);
  });

  test('setup writes default pharmacy configuration including a valid '
      'timezone, and the created admin can log in', () async {
    final admin = await authService.setupInitialPharmacy(
      pharmacyName: 'PharmaCare Test',
      adminName: 'Test Admin',
      adminUsername: 'Admin',
      adminPassword: 's3cret-admin',
    );

    expect(await authService.isSetupRequired(), isFalse);

    final pharmacy = await authDao.getPharmacy();
    expect(pharmacy, isNotNull);
    expect(pharmacy!.name, 'PharmaCare Test');
    // Requirement: a fresh V2 database must never end up with a missing
    // pharmacy timezone.
    expect(pharmacy.timezone, PharmacyDefaults.timezone);
    expect(PharmacyDefaults.isValidTimezone(pharmacy.timezone), isTrue);
    // Schema defaults for the remaining configuration are present.
    expect(pharmacy.country, 'Sudan');
    expect(pharmacy.currency, 'SDG');

    // Default roles are seeded by setup.
    expect(await authDao.getRoleByName(RoleName.admin), isNotNull);
    expect(await authDao.getRoleByName(RoleName.pharmacist), isNotNull);

    // Login operates against the same fresh V2 database.
    final loggedIn = await authService.login('admin', 's3cret-admin');
    expect(loggedIn.id, admin.id);
    expect(loggedIn.username, 'admin');

    await expectLater(
      authService.login('admin', 'wrong-password'),
      throwsA(isA<AuthenticationException>()),
    );
  });

  test('setup rejects an invalid pharmacy timezone', () async {
    await expectLater(
      authService.setupInitialPharmacy(
        pharmacyName: 'PharmaCare Test',
        pharmacyTimezone: 'Not/AZone',
        adminName: 'Test Admin',
        adminUsername: 'admin',
        adminPassword: 's3cret-admin',
      ),
      throwsA(isA<BusinessLogicException>()),
    );
    expect(await authDao.getPharmacy(), isNull);
  });

  test('setup stores an explicitly supplied valid timezone', () async {
    await authService.setupInitialPharmacy(
      pharmacyName: 'PharmaCare Test',
      pharmacyTimezone: 'Asia/Jakarta',
      adminName: 'Test Admin',
      adminUsername: 'admin',
      adminPassword: 's3cret-admin',
    );
    final pharmacy = await authDao.getPharmacy();
    expect(pharmacy!.timezone, 'Asia/Jakarta');
  });
}
