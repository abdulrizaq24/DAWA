import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:intl/intl.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/scaled_values.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/daos/prescription_dao.dart';
import '../data/daos/sale_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';
import 'authorization_service.dart';
import 'sale_service.dart';
import 'sales_pin_service.dart';

class CreatePrescriptionItemInput {
  final String medicineId;
  final double quantityPrescribed;
  final String? directions;
  final String? notes;

  const CreatePrescriptionItemInput({
    required this.medicineId,
    required this.quantityPrescribed,
    this.directions,
    this.notes,
  });
}

class DispenseItemInput {
  final String prescriptionItemId;
  final double quantityToDispense;

  const DispenseItemInput({
    required this.prescriptionItemId,
    required this.quantityToDispense,
  });
}

abstract class IPrescriptionService {
  Future<PrescriptionWithDetails> createPrescription({
    required String pharmacyId,
    required String patientId,
    required String createdById,
    required String prescriberName,
    required DateTime prescriptionDate,
    required List<CreatePrescriptionItemInput> items,
    String? notes,
  });

  /// Feature D: dispensing is authorized by a per-user 4-digit sales
  /// PIN ([salesPin]), exactly like a POS sale. The PIN identifies
  /// the authorizing user; the resulting sale's `soldById` and the
  /// dispense audit actor are DERIVED from the verified PIN owner.
  Future<SaleWithDetails> dispensePrescription({
    required String prescriptionId,
    required String pharmacyId,
    required String salesPin,
    required List<DispenseItemInput> itemsToDispense,
    required SalePaymentInput payment,
  });

  Future<void> cancelPrescription({
    required String prescriptionId,
    required String cancelledById,
    required String reason,
  });
}

class PrescriptionService implements IPrescriptionService {
  final AppDatabase _db;
  final IPrescriptionDao _prescriptionDao;
  final ISaleService _saleService;

  const PrescriptionService(this._db, this._prescriptionDao, this._saleService);

  /// Service-layer authorization guard, built from the same database so
  /// the constructor contract stays unchanged.
  AuthorizationService get _authz => AuthorizationService(AuthDao(_db));

  /// Audit writer, built from the same database (constructor contract
  /// unchanged), mirroring the Item 1 user-management audit pattern.
  IAuditDao get _auditDao => AuditDao(_db);

  /// Sales-PIN verification (Feature D), built from the same database
  /// (constructor contract unchanged). Its verification transaction
  /// commits before the dispense transaction opens.
  SalesPinService get _salesPin =>
      SalesPinService(_db, AuthDao(_db), AuditDao(_db));

  String _generateRxNumber() {
    final now = DateTime.now();
    final dateStr = DateFormat('yyyyMMdd').format(now);
    final randomPart = UuidGenerator.v4().substring(0, 5).toUpperCase();
    return 'RX-$dateStr-$randomPart';
  }

  @override
  Future<PrescriptionWithDetails> createPrescription({
    required String pharmacyId,
    required String patientId,
    required String createdById,
    required String prescriberName,
    required DateTime prescriptionDate,
    required List<CreatePrescriptionItemInput> items,
    String? notes,
  }) async {
    // Creating a prescription has no dedicated matrix row: any
    // authenticated, active user (Admin or Pharmacist) may record one.
    await _authz.resolveActor(createdById);
    if (items.isEmpty) {
      throw const ValidationException(
        'A prescription must contain at least one medicine.',
      );
    }

    final prescriptionId = UuidGenerator.v4();
    final rxNumber = _generateRxNumber();

    return _db.transaction(() async {
      await _prescriptionDao.insertPrescription(
        PrescriptionsCompanion(
          id: Value(prescriptionId),
          pharmacyId: Value(pharmacyId),
          patientId: Value(patientId),
          createdById: Value(createdById),
          prescriptionNumber: Value(rxNumber),
          prescriberName: Value(prescriberName.trim()),
          prescriptionDate: Value(dateTimeToMs(prescriptionDate)),
          status: const Value(PrescriptionStatus.pending),
          notes: Value(notes?.trim()),
          createdAt: Value(nowMs()),
          updatedAt: Value(nowMs()),
        ),
      );

      final itemCompanions = items.map((i) {
        return PrescriptionItemsCompanion(
          id: Value(UuidGenerator.v4()),
          prescriptionId: Value(prescriptionId),
          medicineId: Value(i.medicineId),
          quantityPrescribed: Value(
            ScaledValueConverter.quantityToStorage(i.quantityPrescribed),
          ),
          quantityDispensed: const Value(0),
          directions: Value(i.directions?.trim()),
          notes: Value(i.notes?.trim()),
          createdAt: Value(nowMs()),
          updatedAt: Value(nowMs()),
        );
      }).toList();

      await _prescriptionDao.insertPrescriptionItems(itemCompanions);

      final result = await _prescriptionDao.getById(prescriptionId);
      return result!;
    });
  }

  @override
  Future<SaleWithDetails> dispensePrescription({
    required String prescriptionId,
    required String pharmacyId,
    required String salesPin,
    required List<DispenseItemInput> itemsToDispense,
    required SalePaymentInput payment,
  }) async {
    // Feature D: verify the sales PIN FIRST — it identifies the
    // authorizing user, and the permission check, the sale, and the
    // dispense audit row all attribute to that user. Authorization is
    // checked BEFORE the transaction opens; the atomic dispense below
    // is unchanged.
    final authorizer = await _salesPin.verifySalesPin(
      pharmacyId: pharmacyId,
      pin: salesPin,
    );
    final dispensedById = authorizer.id;
    await _authz.requirePermission(
      dispensedById,
      Permission.dispensePrescription,
    );
    // The ENTIRE dispense — the initial read, validation, the sale (via
    // createSaleInTransaction, which joins this transaction instead of
    // opening its own), the dispensed-quantity updates, and the status
    // update — runs inside ONE atomic transaction. Any failure anywhere
    // rolls back everything: no orphan sale, no deducted stock, and no
    // half-updated prescription that could be dispensed twice.
    return _db.transaction(() async {
      final prescription = await _prescriptionDao.getById(prescriptionId);
      if (prescription == null) {
        throw const NotFoundException('Prescription not found.');
      }

      if (prescription.prescription.status == PrescriptionStatus.dispensed ||
          prescription.prescription.status == PrescriptionStatus.cancelled) {
        throw BusinessLogicException(
          'Prescription with status ${prescription.prescription.status.name} cannot be processed.',
        );
      }

      final cartItems = <SaleCartItemInput>[];
      final updatedQuantities = <String, double>{};

      for (final dispenseReq in itemsToDispense) {
        if (dispenseReq.quantityToDispense <= 0) continue;

        final pItem = prescription.items.firstWhere(
          (it) => it.item.id == dispenseReq.prescriptionItemId,
          orElse: () => throw NotFoundException(
            'Prescription item ${dispenseReq.prescriptionItemId} not found '
            'in this prescription.',
          ),
        );

        // Accumulate against quantities already dispensed *in this request*,
        // not only the stored snapshot — otherwise duplicate entries for the
        // same item each validate against the old total and together can
        // exceed the prescribed quantity (review 02, M2).
        final alreadyDispensed =
            updatedQuantities[pItem.item.id] ??
            ScaledValueConverter.storageToQuantity(
              pItem.item.quantityDispensed,
            );
        final newTotalDispensed =
            alreadyDispensed + dispenseReq.quantityToDispense;

        if (newTotalDispensed >
            ScaledValueConverter.storageToQuantity(
              pItem.item.quantityPrescribed,
            )) {
          throw ValidationException(
            'Dispensed quantity exceeds the prescribed quantity for ${pItem.medicine.name}.',
          );
        }

        updatedQuantities[pItem.item.id] = newTotalDispensed;

        cartItems.add(
          SaleCartItemInput(
            medicineId: pItem.medicine.id,
            medicineName: pItem.medicine.name,
            quantity: dispenseReq.quantityToDispense,
            unitPrice: ScaledValueConverter.storageToMoney(
              pItem.medicine.sellingPrice,
            ),
          ),
        );
      }

      if (cartItems.isEmpty) {
        throw const ValidationException(
          'There are no items available to dispense.',
        );
      }

      // Eksekusi penjualan kasir & pemotongan FEFO melalui SaleService.
      // createSaleInTransaction does NOT open its own transaction: the sale
      // writes join this dispense transaction and commit or roll back with it.
      final saleResult = await _saleService.createSaleInTransaction(
        pharmacyId: pharmacyId,
        soldById: dispensedById,
        patientId: prescription.patient.id,
        items: cartItems,
        payment: payment,
      );

      // Update kuantitas dispensed pada prescription_items
      for (final entry in updatedQuantities.entries) {
        await _prescriptionDao.updateItemDispensedQuantity(
          entry.key,
          entry.value,
        );
      }

      // Refresh data untuk update status resep
      final refreshed = await _prescriptionDao.getById(prescriptionId);
      if (refreshed != null) {
        bool isAllDispensed = true;
        for (final it in refreshed.items) {
          if (it.item.quantityDispensed < it.item.quantityPrescribed) {
            isAllDispensed = false;
            break;
          }
        }

        final nextStatus = isAllDispensed
            ? PrescriptionStatus.dispensed
            : PrescriptionStatus.partiallyDispensed;

        await _prescriptionDao.updateStatus(prescriptionId, nextStatus);
      }

      // Phase F: prescription-to-sale traceability. This audit row is
      // part of the dispense operation's commit contract: it is written
      // INSIDE the same transaction as the sale, the FEFO stock
      // deduction, and the prescription updates above, so it commits
      // with them or not at all. There is deliberately NO error
      // handling around the insert — if it fails, the whole dispense
      // rolls back rather than committing an untraceable sale (unlike
      // the best-effort blocked-sale audit in SaleService). The payload
      // carries only the sale reference and the items dispensed in
      // THIS operation — no patient data. The guarantee covers
      // dispensing performed after this change only; historical
      // sales/prescriptions are never backfilled.
      await _auditDao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(prescription.prescription.pharmacyId),
          actorId: Value(dispensedById),
          action: const Value('prescription.dispensed'),
          entityType: const Value('prescription'),
          entityId: Value(prescriptionId),
          newValues: Value(
            jsonEncode({
              'saleId': saleResult.sale.id,
              'invoiceNumber': saleResult.sale.invoiceNumber,
              'items': [
                for (final item in cartItems)
                  {
                    'medicineId': item.medicineId,
                    'medicineName': item.medicineName,
                    'quantity': item.quantity,
                  },
              ],
            }),
          ),
          createdAt: Value(nowMs()),
        ),
      );

      return saleResult;
    });
  }

  /// Cancels a prescription that is still [PrescriptionStatus.pending] or
  /// [PrescriptionStatus.partiallyDispensed].
  ///
  /// Cancellation closes only the REMAINING undispensed quantity: the
  /// cancelled status is terminal, and the dispensing status guard rejects
  /// any further dispense. Quantities already dispensed, their sales, and
  /// deducted stock are deliberately NOT reversed or restored.
  ///
  /// The status re-read, validation, status update, and audit insert all
  /// run inside ONE transaction — the same serialization boundary the
  /// dispensing flow uses — so a concurrent dispense/cancel pair (or a
  /// repeated cancel) resolves to exactly one winner: the loser re-reads
  /// the new status inside its own transaction and is rejected, leaving
  /// no partial state and no duplicate audit row.
  @override
  Future<void> cancelPrescription({
    required String prescriptionId,
    required String cancelledById,
    required String reason,
  }) async {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw const BusinessLogicException(
        'A cancellation reason is required.',
      );
    }
    await _authz.requirePermission(
      cancelledById,
      Permission.cancelPrescription,
    );

    await _db.transaction(() async {
      final existing = await _prescriptionDao.getById(prescriptionId);
      if (existing == null) {
        throw const NotFoundException('Prescription not found.');
      }

      final previousStatus = existing.prescription.status;
      if (previousStatus != PrescriptionStatus.pending &&
          previousStatus != PrescriptionStatus.partiallyDispensed) {
        throw BusinessLogicException(
          'Prescription with status ${previousStatus.name} cannot be cancelled.',
        );
      }

      await _prescriptionDao.updateStatus(
        prescriptionId,
        PrescriptionStatus.cancelled,
      );

      await _auditDao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(existing.prescription.pharmacyId),
          actorId: Value(cancelledById),
          action: const Value('prescription.cancelled'),
          entityType: const Value('prescription'),
          entityId: Value(prescriptionId),
          newValues: Value(
            jsonEncode({
              'previousStatus': previousStatus.name,
              'newStatus': PrescriptionStatus.cancelled.name,
              'reason': trimmedReason,
            }),
          ),
          createdAt: Value(nowMs()),
        ),
      );
    });
  }
}
