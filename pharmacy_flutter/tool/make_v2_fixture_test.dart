// Throwaway-but-kept generator for the REAL V2 database fixture used
// by the V2 → V3 migration tests (Completion Phase A).
//
// It MUST be run while the application code is still schema V2:
//
//   flutter test tool/make_v2_fixture_test.dart
//
// It writes `test/fixtures/pharmacy_v2_fixture.sqlite`, a genuine V2
// database (created by the production `AppDatabase` + DAOs, so its
// DDL, defaults and `user_version` are exactly what a deployed V2
// install produced). The migration test consumes COPIES of this file
// and asserts against the constants below — if the fixture is ever
// regenerated, keep the constants in sync with
// `test/data/v2_to_v3_migration_test.dart`.
//
// Seeded constants:
// - pharmacy:  fixture-pharmacy-1 / "Fixture Pharmacy"
// - role:      fixture-role-admin (admin)
// - admin:     fixture-admin-1 / "fixtureadmin"
// - patient 1: fixture-patient-1 / P-FIXTURE-001, Amina Hassan,
//              DOB 1990-05-17 UTC, sex female, phone +249912345678,
//              address "123 Nile Street, Khartoum", notes set
// - patient 2: fixture-patient-2 / P-FIXTURE-002, Omar, sex male,
//              all other optional fields null
// - prescription: fixture-rx-1 / RX-FIXTURE-001 for patient 1
// - sale 1: fixture-sale-1 / INV-FIXTURE-001, patientId = patient 1,
//           total 10000 (storage), completed
// - sale 2: fixture-sale-2 / INV-FIXTURE-002, patientId NULL,
//           total 5000 (storage), completed
// (Sale ITEM rows are deliberately not seeded: the migration contract
// concerns the sales rows and their patient linkage, and the service
// history reads tolerate a sale without items.)

import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/patient_dao.dart';
import 'package:pharmacy_flutter/data/daos/prescription_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('generate the V2 fixture database', () async {
    final dir = Directory('test/fixtures');
    await dir.create(recursive: true);
    final file = File('${dir.path}/pharmacy_v2_fixture.sqlite');
    for (final suffix in const ['', '-wal', '-shm']) {
      final f = File('${file.path}$suffix');
      if (await f.exists()) await f.delete();
    }

    final db = AppDatabase(NativeDatabase(file));
    try {
      final authDao = AuthDao(db);
      await authDao.insertPharmacy(
        PharmaciesCompanion(
          id: const drift.Value('fixture-pharmacy-1'),
          name: const drift.Value('Fixture Pharmacy'),
        ),
      );
      final role = await authDao.insertRole(
        RolesCompanion(
          id: const drift.Value('fixture-role-admin'),
          name: const drift.Value(RoleName.admin),
        ),
      );
      await authDao.insertUser(
        UsersCompanion(
          id: const drift.Value('fixture-admin-1'),
          pharmacyId: const drift.Value('fixture-pharmacy-1'),
          roleId: drift.Value(role.id),
          name: const drift.Value('Fixture Admin'),
          username: const drift.Value('fixtureadmin'),
          passwordHash: const drift.Value('hash'),
        ),
      );

      final patientDao = PatientDao(db);
      const ts = 1700000000000;
      final dobMs = DateTime.utc(1990, 5, 17).millisecondsSinceEpoch;
      await patientDao.insert(
        PatientsCompanion(
          id: const drift.Value('fixture-patient-1'),
          pharmacyId: const drift.Value('fixture-pharmacy-1'),
          patientNumber: const drift.Value('P-FIXTURE-001'),
          firstName: const drift.Value('Amina'),
          lastName: const drift.Value('Hassan'),
          dateOfBirth: drift.Value(dobMs),
          sex: const drift.Value('female'),
          phone: const drift.Value('+249912345678'),
          address: const drift.Value('123 Nile Street, Khartoum'),
          notes: const drift.Value('Fixture patient one'),
          createdAt: const drift.Value(ts),
          updatedAt: const drift.Value(ts),
        ),
      );
      await patientDao.insert(
        PatientsCompanion(
          id: const drift.Value('fixture-patient-2'),
          pharmacyId: const drift.Value('fixture-pharmacy-1'),
          patientNumber: const drift.Value('P-FIXTURE-002'),
          firstName: const drift.Value('Omar'),
          sex: const drift.Value('male'),
          createdAt: const drift.Value(ts),
          updatedAt: const drift.Value(ts),
        ),
      );

      final prescriptionDao = PrescriptionDao(db);
      await prescriptionDao.insertPrescription(
        PrescriptionsCompanion(
          id: const drift.Value('fixture-rx-1'),
          pharmacyId: const drift.Value('fixture-pharmacy-1'),
          patientId: const drift.Value('fixture-patient-1'),
          createdById: const drift.Value('fixture-admin-1'),
          prescriptionNumber: const drift.Value('RX-FIXTURE-001'),
          prescriberName: const drift.Value('Dr. Fixture'),
          prescriptionDate: const drift.Value(1700000100000),
          status: const drift.Value(PrescriptionStatus.pending),
          createdAt: const drift.Value(ts),
          updatedAt: const drift.Value(ts),
        ),
      );

      final saleDao = SaleDao(db);
      await saleDao.insertSale(
        SalesCompanion(
          id: const drift.Value('fixture-sale-1'),
          pharmacyId: const drift.Value('fixture-pharmacy-1'),
          patientId: const drift.Value('fixture-patient-1'),
          soldById: const drift.Value('fixture-admin-1'),
          invoiceNumber: const drift.Value('INV-FIXTURE-001'),
          subtotal: const drift.Value(10000),
          total: const drift.Value(10000),
          status: const drift.Value(SaleStatus.completed),
          saleDate: const drift.Value(1700000200000),
          createdAt: const drift.Value(ts),
          updatedAt: const drift.Value(ts),
        ),
      );
      await saleDao.insertSale(
        SalesCompanion(
          id: const drift.Value('fixture-sale-2'),
          pharmacyId: const drift.Value('fixture-pharmacy-1'),
          soldById: const drift.Value('fixture-admin-1'),
          invoiceNumber: const drift.Value('INV-FIXTURE-002'),
          subtotal: const drift.Value(5000),
          total: const drift.Value(5000),
          status: const drift.Value(SaleStatus.completed),
          saleDate: const drift.Value(1700000300000),
          createdAt: const drift.Value(ts),
          updatedAt: const drift.Value(ts),
        ),
      );
    } finally {
      await db.close();
    }

    // Verify the artifact REALLY is a V2 database before anything
    // relies on it: user_version 2, and no is_active column yet.
    final raw = sqlite3.open(file.path, mode: OpenMode.readOnly);
    try {
      final version = raw.select('PRAGMA user_version').single.values.single;
      expect(version, 2, reason: 'fixture must be schema V2');
      final columns = raw
          .select('PRAGMA table_info(patients)')
          .map((r) => r['name'] as String)
          .toList();
      expect(
        columns,
        isNot(contains('is_active')),
        reason: 'fixture patients table must predate the V3 column',
      );
      // ignore: avoid_print
      print('fixture patients columns: $columns');
    } finally {
      raw.dispose();
    }
    expect(await file.exists(), isTrue);
  });
}
