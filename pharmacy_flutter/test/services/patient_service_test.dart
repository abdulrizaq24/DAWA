import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/patient_dao.dart';
import 'package:pharmacy_flutter/data/daos/prescription_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/patient_service.dart';

/// Completion Phase A: patient management through PatientService —
/// RBAC for both roles, pharmacy isolation, validation, atomic
/// audit with the sensitive-data minimization policy, activation /
/// deactivation, and relationship-based history (prescriptions and
/// patient-linked sales as two independent lists).
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late PatientDao patientDao;
  late PrescriptionDao prescriptionDao;
  late SaleDao saleDao;
  late PatientService service;

  final pharmacyId = UuidGenerator.v4();
  final otherPharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final inactiveId = UuidGenerator.v4();
  final otherAdminId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    patientDao = PatientDao(db);
    prescriptionDao = PrescriptionDao(db);
    saleDao = SaleDao(db);
    service = PatientService(
      db,
      authDao,
      patientDao,
      prescriptionDao,
      saleDao,
      AuditDao(db),
    );

    for (final entry in [
      (pharmacyId, 'Apotek Sehat'),
      (otherPharmacyId, 'Apotek Lain'),
    ]) {
      await authDao.insertPharmacy(
        PharmaciesCompanion(
          id: drift.Value(entry.$1),
          name: drift.Value(entry.$2),
        ),
      );
    }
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
      String pharmacy,
      Role role, {
      bool active = true,
    }) => authDao.insertUser(
      UsersCompanion(
        id: drift.Value(id),
        pharmacyId: drift.Value(pharmacy),
        roleId: drift.Value(role.id),
        name: drift.Value(username),
        username: drift.Value(username),
        passwordHash: const drift.Value('hash'),
        isActive: drift.Value(active),
      ),
    );
    await seedUser(adminId, 'admin', pharmacyId, adminRole);
    await seedUser(pharmacistId, 'pharmacist', pharmacyId, pharmacistRole);
    await seedUser(
      inactiveId,
      'inactive',
      pharmacyId,
      pharmacistRole,
      active: false,
    );
    await seedUser(otherAdminId, 'other-admin', otherPharmacyId, adminRole);
  });

  tearDown(() async {
    await db.close();
  });

  Future<List<AuditLog>> auditsFor(String action) async {
    final all = await db.select(db.auditLogs).get();
    return all.where((a) => a.action == action).toList();
  }

  const fullInput = PatientInput(
    firstName: 'Amina',
    lastName: 'Hassan',
    sex: 'Female',
    phone: '+249912345678',
    address: '123 Nile Street',
    notes: 'Prefers morning appointments',
  );

  group('creation + RBAC', () {
    test(
      'admin creates a patient: fields persisted, active by default, '
      'audit carries identity fields only (no phone/address/notes)',
      () async {
        final created = await service.createPatient(adminId, fullInput);

        expect(created.isActive, isTrue);
        expect(created.pharmacyId, pharmacyId);
        expect(created.patientNumber, startsWith('P'));
        expect(created.firstName, 'Amina');
        expect(created.lastName, 'Hassan');
        expect(created.sex, 'female'); // normalized to lowercase
        expect(created.phone, '+249912345678');
        expect(created.address, '123 Nile Street');

        final audits = await auditsFor('patient.created');
        expect(audits, hasLength(1));
        expect(audits.single.actorId, adminId);
        expect(audits.single.pharmacyId, pharmacyId);
        expect(audits.single.entityType, 'patient');
        expect(audits.single.entityId, created.id);
        final payload = audits.single.newValues!;
        final decoded = jsonDecode(payload) as Map<String, dynamic>;
        expect(decoded['patientNumber'], created.patientNumber);
        expect(decoded['firstName'], 'Amina');
        expect(decoded['lastName'], 'Hassan');
        // Sensitive-data policy: values never reach the audit log.
        expect(payload, isNot(contains('+249912345678')));
        expect(payload, isNot(contains('Nile Street')));
        expect(payload, isNot(contains('morning appointments')));
      },
    );

    test('pharmacist has full operational patient management', () async {
      final created = await service.createPatient(
        pharmacistId,
        const PatientInput(firstName: 'Omar'),
      );
      expect(created.firstName, 'Omar');

      final updated = await service.updatePatient(
        pharmacistId,
        created.id,
        const PatientInput(firstName: 'Omar', lastName: 'Ali'),
      );
      expect(updated.lastName, 'Ali');

      final deactivated = await service.setPatientActive(
        pharmacistId,
        created.id,
        false,
      );
      expect(deactivated.isActive, isFalse);
    });

    test('generated patient numbers are unique across many creates', () async {
      final numbers = <String>{};
      for (var i = 0; i < 25; i++) {
        final p = await service.createPatient(
          adminId,
          PatientInput(firstName: 'Patient $i'),
        );
        numbers.add(p.patientNumber);
      }
      expect(numbers, hasLength(25));
    });

    test('unknown and inactive actors are rejected everywhere', () async {
      await expectLater(
        service.createPatient('no-such-user', fullInput),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        service.createPatient(inactiveId, fullInput),
        throwsA(isA<AuthorizationException>()),
      );
      await expectLater(
        service.listPatients('no-such-user'),
        throwsA(isA<AuthorizationException>()),
      );
      // Nothing was written.
      expect(await patientDao.getAll(pharmacyId), isEmpty);
      expect(await auditsFor('patient.created'), isEmpty);
    });
  });

  group('validation', () {
    test('invalid inputs are rejected and write nothing', () async {
      final futureDob = DateTime.now()
          .add(const Duration(days: 1))
          .millisecondsSinceEpoch;
      final badInputs = <PatientInput>[
        const PatientInput(firstName: '   '),
        PatientInput(firstName: 'X', dateOfBirthMs: futureDob),
        const PatientInput(firstName: 'X', dateOfBirthMs: 0),
        const PatientInput(firstName: 'X', sex: 'unknown'),
        const PatientInput(firstName: 'X', phone: '12'),
        const PatientInput(firstName: 'X', phone: 'call-me-maybe'),
      ];
      for (final input in badInputs) {
        await expectLater(
          service.createPatient(adminId, input),
          throwsA(isA<ValidationException>()),
          reason: 'input must be rejected: ${input.firstName}/${input.sex}',
        );
      }
      expect(await patientDao.getAll(pharmacyId), isEmpty);
      expect(await auditsFor('patient.created'), isEmpty);
    });

    test('a valid date of birth and sex variants are accepted', () async {
      final dob = DateTime.utc(1985, 3, 2).millisecondsSinceEpoch;
      final p = await service.createPatient(
        adminId,
        PatientInput(firstName: 'Sara', dateOfBirthMs: dob, sex: 'OTHER'),
      );
      expect(p.dateOfBirth, dob);
      expect(p.sex, 'other');
    });
  });

  group('update + audit policy', () {
    test('update records old→new for non-sensitive fields and field '
        'NAMES only for phone/address/notes', () async {
      final created = await service.createPatient(adminId, fullInput);

      final updated = await service.updatePatient(
        adminId,
        created.id,
        const PatientInput(
          firstName: 'Amina',
          lastName: 'Hassan Ali',
          sex: 'female',
          phone: '+249900000000',
          address: '456 River Road',
          notes: 'Prefers morning appointments',
        ),
      );
      expect(updated.lastName, 'Hassan Ali');
      expect(updated.phone, '+249900000000');

      final audits = await auditsFor('patient.updated');
      expect(audits, hasLength(1));
      final oldValues =
          jsonDecode(audits.single.oldValues!) as Map<String, dynamic>;
      final newValues =
          jsonDecode(audits.single.newValues!) as Map<String, dynamic>;
      expect(oldValues['lastName'], 'Hassan');
      expect(newValues['lastName'], 'Hassan Ali');
      expect(newValues['changedFields'], ['phone', 'address']);
      // Neither the old nor the new contact values appear anywhere.
      final rawPayload = '${audits.single.oldValues}${audits.single.newValues}';
      expect(rawPayload, isNot(contains('+249912345678')));
      expect(rawPayload, isNot(contains('+249900000000')));
      expect(rawPayload, isNot(contains('Nile Street')));
      expect(rawPayload, isNot(contains('River Road')));
    });

    test('updating another pharmacy\'s patient is NotFound and changes '
        'nothing', () async {
      final foreign = await service.createPatient(
        otherAdminId,
        const PatientInput(firstName: 'Foreign'),
      );
      await expectLater(
        service.updatePatient(
          adminId,
          foreign.id,
          const PatientInput(firstName: 'Hijacked'),
        ),
        throwsA(isA<NotFoundException>()),
      );
      final after = await patientDao.getById(foreign.id);
      expect(after!.firstName, 'Foreign');
      expect(await auditsFor('patient.updated'), isEmpty);
    });
  });

  group('activation', () {
    test('deactivate/reactivate audit each transition; repeating the '
        'current state is a no-op without audit', () async {
      final created = await service.createPatient(adminId, fullInput);

      final off = await service.setPatientActive(adminId, created.id, false);
      expect(off.isActive, isFalse);
      expect(await auditsFor('patient.deactivated'), hasLength(1));

      final offAgain = await service.setPatientActive(
        adminId,
        created.id,
        false,
      );
      expect(offAgain.isActive, isFalse);
      expect(await auditsFor('patient.deactivated'), hasLength(1));

      final on = await service.setPatientActive(adminId, created.id, true);
      expect(on.isActive, isTrue);
      final activations = await auditsFor('patient.activated');
      expect(activations, hasLength(1));
      expect(activations.single.actorId, adminId);
      expect(activations.single.entityId, created.id);
    });

    test('deactivation preserves prescriptions and sales history', () async {
      final created = await service.createPatient(adminId, fullInput);
      await prescriptionDao.insertPrescription(
        PrescriptionsCompanion(
          id: drift.Value(UuidGenerator.v4()),
          pharmacyId: drift.Value(pharmacyId),
          patientId: drift.Value(created.id),
          prescriptionNumber: const drift.Value('RX-1'),
          prescriberName: const drift.Value('Dr. A'),
          prescriptionDate: const drift.Value(1700000100000),
        ),
      );
      await service.setPatientActive(adminId, created.id, false);

      final history = await service.getPatientHistory(adminId, created.id);
      expect(history.prescriptions, hasLength(1));
      expect(history.patient.isActive, isFalse);
    });
  });

  group('listing, search and isolation', () {
    test('search matches name/number/phone; activeOnly filters', () async {
      final amina = await service.createPatient(adminId, fullInput);
      await service.createPatient(
        adminId,
        const PatientInput(firstName: 'Omar', phone: '+249955555555'),
      );
      await service.setPatientActive(adminId, amina.id, false);

      expect(await service.listPatients(adminId), hasLength(2));
      expect(
        await service.listPatients(adminId, activeOnly: true),
        hasLength(1),
      );
      final byName = await service.listPatients(adminId, search: 'amina');
      expect(byName.single.id, amina.id);
      final byPhone = await service.listPatients(adminId, search: '55555555');
      expect(byPhone, hasLength(1));
      final byNumber = await service.listPatients(
        adminId,
        search: amina.patientNumber,
      );
      expect(byNumber.single.id, amina.id);
    });

    test('another pharmacy\'s patients are invisible', () async {
      final foreign = await service.createPatient(
        otherAdminId,
        const PatientInput(firstName: 'Foreign'),
      );
      expect(await service.listPatients(adminId), isEmpty);
      await expectLater(
        service.getPatient(adminId, foreign.id),
        throwsA(isA<NotFoundException>()),
      );
      await expectLater(
        service.setPatientActive(adminId, foreign.id, false),
        throwsA(isA<NotFoundException>()),
      );
      await expectLater(
        service.getPatientHistory(adminId, foreign.id),
        throwsA(isA<NotFoundException>()),
      );
    });
  });

  group('history', () {
    test('prescriptions and patient-linked sales come back newest '
        'first, as separate lists; walk-in sales never appear', () async {
      final patient = await service.createPatient(adminId, fullInput);
      final other = await service.createPatient(
        adminId,
        const PatientInput(firstName: 'Other'),
      );

      Future<void> seedRx(String number, int date) =>
          prescriptionDao.insertPrescription(
            PrescriptionsCompanion(
              id: drift.Value(UuidGenerator.v4()),
              pharmacyId: drift.Value(pharmacyId),
              patientId: drift.Value(patient.id),
              prescriptionNumber: drift.Value(number),
              prescriberName: const drift.Value('Dr. A'),
              prescriptionDate: drift.Value(date),
            ),
          );
      await seedRx('RX-OLD', 1700000100000);
      await seedRx('RX-NEW', 1700000200000);

      Future<void> seedSale(String invoice, int date, {String? forPatient}) =>
          saleDao.insertSale(
            SalesCompanion(
              id: drift.Value(UuidGenerator.v4()),
              pharmacyId: drift.Value(pharmacyId),
              patientId: drift.Value(forPatient),
              invoiceNumber: drift.Value(invoice),
              subtotal: const drift.Value(1000),
              total: const drift.Value(1000),
              status: const drift.Value(SaleStatus.completed),
              saleDate: drift.Value(date),
            ),
          );
      await seedSale('INV-OLD', 1700000100000, forPatient: patient.id);
      await seedSale('INV-NEW', 1700000300000, forPatient: patient.id);
      await seedSale('INV-WALKIN', 1700000400000);
      await seedSale('INV-OTHER', 1700000500000, forPatient: other.id);

      final history = await service.getPatientHistory(adminId, patient.id);
      expect(
        history.prescriptions
            .map((h) => h.prescription.prescriptionNumber)
            .toList(),
        ['RX-NEW', 'RX-OLD'],
      );
      expect(history.sales.map((h) => h.sale.invoiceNumber).toList(), [
        'INV-NEW',
        'INV-OLD',
      ]);
      // Every returned sale really is linked to this patient.
      expect(
        history.sales.every((h) => h.sale.patientId == patient.id),
        isTrue,
      );
    });
  });
}
