import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/password_hasher.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/patient_dao.dart';
import 'package:pharmacy_flutter/data/daos/prescription_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/prescription_service.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';
import 'package:pharmacy_flutter/services/sales_pin_service.dart';

/// Feature D: sales-PIN administration, verification, lockout, and
/// sale attribution. All state lives in a disposable in-memory
/// database; PINs used here are fixture values, never real ones.
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late SalesPinService pinService;
  late SaleService saleService;
  late PrescriptionService prescriptionService;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final noPinId = UuidGenerator.v4();
  final inactiveId = UuidGenerator.v4();
  final patientId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();
  late String batchId;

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

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    pinService = SalesPinService(db, authDao, AuditDao(db));
    saleService = SaleService(db, SaleDao(db), BatchDao(db), InventoryDao(db));
    prescriptionService = PrescriptionService(
      db,
      PrescriptionDao(db),
      saleService,
    );

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('PIN Pharmacy'),
        timezone: const drift.Value('Africa/Khartoum'),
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
    await seedUser(adminId, 'admin', adminRole);
    await seedUser(pharmacistId, 'pharmacist', pharmacistRole);
    await seedUser(noPinId, 'nopin', pharmacistRole);
    await seedUser(inactiveId, 'inactive', pharmacistRole, active: false);

    await PatientDao(db).insert(
      PatientsCompanion(
        id: drift.Value(patientId),
        pharmacyId: drift.Value(pharmacyId),
        patientNumber: const drift.Value('RM-001'),
        firstName: const drift.Value('Ahmad'),
      ),
    );
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('General'),
          ),
        );
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(medicineId),
            pharmacyId: drift.Value(pharmacyId),
            categoryId: drift.Value(categoryId),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(100)),
          ),
        );
    batchId = UuidGenerator.v4();
    await BatchDao(db).insert(
      BatchesCompanion(
        id: drift.Value(batchId),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: const drift.Value('PIN-001'),
        expiryDate: drift.Value(
          PharmacyTime.expiryDatePlusDays(
            PharmacyTime.todayExpiryString(),
            365,
          ),
        ),
        purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(70)),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(10),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(10),
        ),
      ),
    );
  });

  tearDown(() async {
    await db.close();
  });

  Future<Pharmacy> pharmacyRow() => (db.select(
    db.pharmacies,
  )..where((t) => t.id.equals(pharmacyId))).getSingle();

  Future<double> stockQty() async {
    final batch = await (db.select(
      db.batches,
    )..where((t) => t.id.equals(batchId))).getSingle();
    return ScaledValueConverter.storageToQuantity(batch.currentQuantity);
  }

  group('administration', () {
    test('admin sets a PIN for another user; verification returns '
        'that user', () async {
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
        pin: '1234',
      );
      expect(await pinService.userHasSalesPin(pharmacistId), isTrue);
      final authorizer = await pinService.verifySalesPin(
        pharmacyId: pharmacyId,
        pin: '1234',
      );
      expect(authorizer.id, pharmacistId);
    });

    test('a user sets their own PIN', () async {
      await pinService.setSalesPin(
        actorId: pharmacistId,
        targetUserId: pharmacistId,
        pin: '4321',
      );
      final authorizer = await pinService.verifySalesPin(
        pharmacyId: pharmacyId,
        pin: '4321',
      );
      expect(authorizer.id, pharmacistId);
    });

    test('a non-admin cannot set another user\'s PIN', () async {
      await expectLater(
        pinService.setSalesPin(
          actorId: pharmacistId,
          targetUserId: adminId,
          pin: '1234',
        ),
        throwsA(isA<AuthorizationException>()),
      );
      expect(await pinService.userHasSalesPin(adminId), isFalse);
    });

    test('PIN format is enforced: exactly 4 digits', () async {
      for (final bad in ['123', '12345', '12a4', '']) {
        await expectLater(
          pinService.setSalesPin(
            actorId: adminId,
            targetUserId: pharmacistId,
            pin: bad,
          ),
          throwsA(isA<ValidationException>()),
          reason: 'PIN "$bad" must be rejected',
        );
      }
      expect(await pinService.userHasSalesPin(pharmacistId), isFalse);
    });

    test('only the bcrypt hash is stored, never the PIN', () async {
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
        pin: '1234',
      );
      final user = await authDao.getUserById(pharmacistId);
      expect(user!.salesPinHash, isNotNull);
      expect(user.salesPinHash, isNot('1234'));
      expect(user.salesPinHash, startsWith('\$2'));
      expect(
        const BcryptPasswordHasher().verify('1234', user.salesPinHash!),
        isTrue,
      );
    });

    test('reset replaces the PIN; remove deletes it', () async {
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
        pin: '1234',
      );
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
        pin: '9876',
      );
      await expectLater(
        pinService.verifySalesPin(pharmacyId: pharmacyId, pin: '1234'),
        throwsA(isA<PinAuthorizationException>()),
      );
      final authorizer = await pinService.verifySalesPin(
        pharmacyId: pharmacyId,
        pin: '9876',
      );
      expect(authorizer.id, pharmacistId);

      await pinService.removeSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
      );
      expect(await pinService.userHasSalesPin(pharmacistId), isFalse);
      await expectLater(
        pinService.verifySalesPin(pharmacyId: pharmacyId, pin: '9876'),
        throwsA(isA<PinAuthorizationException>()),
      );
    });
  });

  group('verification failures are generic', () {
    test('wrong PIN fails with the generic exception and message', () async {
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
        pin: '1234',
      );
      await expectLater(
        pinService.verifySalesPin(pharmacyId: pharmacyId, pin: '5555'),
        throwsA(
          isA<PinAuthorizationException>().having(
            (e) => e.message,
            'message',
            'Sales PIN authorization failed.',
          ),
        ),
      );
    });

    test('a user without a PIN cannot authorize', () async {
      expect(await pinService.userHasSalesPin(noPinId), isFalse);
      await expectLater(
        pinService.verifySalesPin(pharmacyId: pharmacyId, pin: '7777'),
        throwsA(isA<PinAuthorizationException>()),
      );
    });

    test('an inactive user\'s PIN never authorizes', () async {
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: inactiveId,
        pin: '9999',
      );
      await expectLater(
        pinService.verifySalesPin(pharmacyId: pharmacyId, pin: '9999'),
        throwsA(isA<PinAuthorizationException>()),
      );
    });
  });

  group('lockout', () {
    test('5 failures lock verification for 15 minutes; even the '
        'correct PIN is rejected while locked; the lock expires', () async {
      var now = DateTime(2026, 11, 20, 10, 0);
      final clocked = SalesPinService(
        db,
        authDao,
        AuditDao(db),
        const BcryptPasswordHasher(),
        () => now,
      );
      await clocked.setSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
        pin: '1234',
      );
      for (var i = 0; i < SalesPinService.maxFailedAttempts; i++) {
        await expectLater(
          clocked.verifySalesPin(pharmacyId: pharmacyId, pin: '5555'),
          throwsA(isA<PinAuthorizationException>()),
        );
      }
      final locked = await pharmacyRow();
      expect(locked.pinFailedAttempts, SalesPinService.maxFailedAttempts);
      expect(
        locked.pinLockedUntil,
        now.millisecondsSinceEpoch +
            SalesPinService.lockoutDuration.inMilliseconds,
      );
      // Correct PIN while locked: rejected BEFORE any hash check.
      await expectLater(
        clocked.verifySalesPin(pharmacyId: pharmacyId, pin: '1234'),
        throwsA(isA<PinLockedException>()),
      );
      // After the lockout window the correct PIN works and the
      // counter resets.
      now = now.add(const Duration(minutes: 16));
      final authorizer = await clocked.verifySalesPin(
        pharmacyId: pharmacyId,
        pin: '1234',
      );
      expect(authorizer.id, pharmacistId);
      final after = await pharmacyRow();
      expect(after.pinFailedAttempts, 0);
      expect(after.pinLockedUntil, isNull);
    });

    test('concurrent failed attempts cannot slip past the limit: '
        'the counter stops at 5 and the pharmacy locks', () async {
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
        pin: '1234',
      );
      final outcomes = await Future.wait([
        for (var i = 0; i < 10; i++)
          pinService
              .verifySalesPin(pharmacyId: pharmacyId, pin: '5555')
              .then<Object?>((_) => null)
              .catchError((Object e) => e),
      ]);
      expect(outcomes.whereType<PinAuthorizationException>(), hasLength(10));
      final row = await pharmacyRow();
      expect(row.pinFailedAttempts, SalesPinService.maxFailedAttempts);
      expect(row.pinLockedUntil, isNotNull);
    });
  });

  group('sale attribution', () {
    Future<void> seedPins() async {
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: adminId,
        pin: '5678',
      );
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
        pin: '1234',
      );
    }

    test('createSale attributes the sale to the PIN authorizer, '
        'not to any session user', () async {
      await seedPins();
      final result = await saleService.createSale(
        pharmacyId: pharmacyId,
        salesPin: '1234',
        items: [
          SaleCartItemInput(
            medicineId: medicineId,
            medicineName: 'Paracetamol 500mg',
            quantity: 1,
            unitPrice: 100,
          ),
        ],
        payment: const SalePaymentInput(
          method: PaymentMethod.cash,
          amount: 100,
        ),
      );
      expect(result.sale.soldById, pharmacistId);
      final stored = await db.select(db.sales).get();
      expect(stored.single.soldById, pharmacistId);
    });

    test('a wrong PIN creates no sale and moves no stock', () async {
      await seedPins();
      await expectLater(
        saleService.createSale(
          pharmacyId: pharmacyId,
          salesPin: '5555',
          items: [
            SaleCartItemInput(
              medicineId: medicineId,
              medicineName: 'Paracetamol 500mg',
              quantity: 1,
              unitPrice: 100,
            ),
          ],
          payment: const SalePaymentInput(
            method: PaymentMethod.cash,
            amount: 100,
          ),
        ),
        throwsA(isA<PinAuthorizationException>()),
      );
      expect(await db.select(db.sales).get(), isEmpty);
      expect(await stockQty(), 10.0);
    });

    test('dispense attributes the sale and the audit event to the '
        'PIN authorizer', () async {
      await seedPins();
      final rx = await prescriptionService.createPrescription(
        pharmacyId: pharmacyId,
        patientId: patientId,
        createdById: pharmacistId,
        prescriberName: 'dr. Test',
        prescriptionDate: DateTime.now(),
        items: [
          CreatePrescriptionItemInput(
            medicineId: medicineId,
            quantityPrescribed: 2.0,
          ),
        ],
      );
      final result = await prescriptionService.dispensePrescription(
        prescriptionId: rx.prescription.id,
        pharmacyId: pharmacyId,
        salesPin: '5678', // the ADMIN's PIN authorizes this dispense
        itemsToDispense: [
          DispenseItemInput(
            prescriptionItemId: rx.items.first.item.id,
            quantityToDispense: 2.0,
          ),
        ],
        payment: const SalePaymentInput(
          method: PaymentMethod.cash,
          amount: 200,
        ),
      );
      expect(result.sale.soldById, adminId);
      final events = await (db.select(
        db.auditLogs,
      )..where((t) => t.action.equals('prescription.dispensed'))).get();
      expect(events, hasLength(1));
      expect(events.single.actorId, adminId);
    });
  });

  group('audit safety', () {
    test('PIN administration and lockout audit rows carry no PIN '
        'material in any field', () async {
      await pinService.setSalesPin(
        actorId: adminId,
        targetUserId: pharmacistId,
        pin: '1234',
      );
      for (var i = 0; i < SalesPinService.maxFailedAttempts; i++) {
        await expectLater(
          pinService.verifySalesPin(pharmacyId: pharmacyId, pin: '5555'),
          throwsA(isA<PinAuthorizationException>()),
        );
      }
      final rows =
          await (db.select(db.auditLogs)..where(
                (t) => t.action.isIn([
                  'user.sales_pin_set',
                  'user.sales_pin_removed',
                  'pharmacy.sales_pin_lockout',
                ]),
              ))
              .get();
      expect(rows, isNotEmpty);
      for (final row in rows) {
        expect(row.oldValues, isNull, reason: row.action);
        expect(row.newValues, isNull, reason: row.action);
        final allText = [
          row.action,
          row.entityType,
          row.entityId ?? '',
          row.actorId ?? '',
        ].join('|');
        expect(allText.contains('1234'), isFalse, reason: row.action);
        expect(allText.contains('5555'), isFalse, reason: row.action);
      }
      final lockoutRows = rows
          .where((r) => r.action == 'pharmacy.sales_pin_lockout')
          .toList();
      expect(lockoutRows, hasLength(1));
    });
  });
}
