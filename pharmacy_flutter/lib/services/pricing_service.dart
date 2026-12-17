import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/scaled_values.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/database/database.dart';
import 'authorization_service.dart';

/// Automatic Selling Price (Option A, Schema V4).
///
/// A medicine's selling price is derived from the purchase cost of
/// the stock that physically remains:
///
///     selling = weightedAverageUnitCost × (1 + markup)
///
/// where the weighted average runs over EVERY batch of the medicine
/// with `currentQuantity > 0` — expired batches included, because
/// the brief's formula is over physical remaining stock and the
/// batch's cost was really paid. Prices are medicine-wide; historical
/// sale prices are never touched (sale_items store unitPrice
/// snapshots taken at sale time).
///
/// All arithmetic is INTEGER-exact on the scaled storage values
/// (purchasePrice ×100, quantities ×1000) following the milli-cent
/// pattern established by ReportDao's expired-stock valuation — no
/// floating point anywhere in the calculation.
///
/// Recalculation NEVER overwrites a manual override
/// (`medicines.sellingPriceIsOverride`) and NEVER zeroes a price
/// when stock is fully depleted: with no remaining stock there is no
/// cost basis, so the last computed price stands until new stock
/// arrives.
class PricingService {
  final AppDatabase _db;
  final IAuditDao _auditDao;
  final AuthorizationService _authz;

  PricingService(this._db, IAuthDao authDao, this._auditDao)
    : _authz = AuthorizationService(authDao);

  // ---------------------------------------------------------------------------
  // Pure calculation
  // ---------------------------------------------------------------------------

  /// The full price computation over [batches] (only entries with
  /// `currentQuantity > 0` contribute), or null when no batch has
  /// remaining stock — there is no cost basis to price from.
  static PriceComputation? computePrice(
    List<({int purchasePrice, int currentQuantity})> batches,
    int markupPercentX100,
  ) {
    var totalMilliCents = 0;
    var totalQuantity = 0;
    for (final batch in batches) {
      if (batch.currentQuantity <= 0) continue;
      totalMilliCents += batch.purchasePrice * batch.currentQuantity;
      totalQuantity += batch.currentQuantity;
    }
    if (totalQuantity == 0) return null;
    // WAC (×100) = totalMilliCents / totalQuantity, kept rational.
    // selling (×100) = WAC × (10000 + markup) / 10000
    //                = totalMilliCents × (10000 + markup)
    //                  / (totalQuantity × 10000), rounded half-up.
    final selling = _roundHalfUpDiv(
      totalMilliCents * (10000 + markupPercentX100),
      totalQuantity * 10000,
    );
    return PriceComputation(
      totalQuantityStorage: totalQuantity,
      weightedAverageCostStorage: _roundHalfUpDiv(
        totalMilliCents,
        totalQuantity,
      ),
      markupPercentX100: markupPercentX100,
      sellingPriceStorage: selling,
    );
  }

  /// The calculated selling price (storage ×100) for [batches] under
  /// [markupPercentX100], or null when no batch has remaining stock.
  ///
  /// Worked example from the brief: batches of 1000 units @ 400 and
  /// 2000 units @ 500 (quantities 1000000 and 2000000 in ×1000
  /// storage), markup 3000 (30%) → WAC 4.6667 → 6.07 → **607**.
  static int? calculateSellingPriceStorage(
    List<({int purchasePrice, int currentQuantity})> batches,
    int markupPercentX100,
  ) => computePrice(batches, markupPercentX100)?.sellingPriceStorage;

  /// Round-half-up integer division for non-negative values:
  /// floor((2n + d) / 2d), exact at the .5 boundary.
  static int _roundHalfUpDiv(int numerator, int denominator) =>
      (2 * numerator + denominator) ~/ (2 * denominator);

  // ---------------------------------------------------------------------------
  // Markup percent text (exact, no floating point)
  // ---------------------------------------------------------------------------

  /// Formats a stored markup (hundredths of a percent) as a percent
  /// number with up to 2 decimals: 3000 → "30", 3050 → "30.5",
  /// 1250 → "12.5", 1225 → "12.25".
  static String formatMarkupPercent(int markupPercentX100) {
    final whole = markupPercentX100 ~/ 100;
    final fraction = markupPercentX100 % 100;
    if (fraction == 0) return '$whole';
    if (fraction % 10 == 0) return '$whole.${fraction ~/ 10}';
    return '$whole.${fraction.toString().padLeft(2, '0')}';
  }

  /// Parses a percent string EXACTLY into hundredths of a percent
  /// via string arithmetic — "12.5" → 1250, "12.25" → 1225, "30" →
  /// 3000. Returns null for anything that is not a non-negative
  /// number with at most 2 decimal places (no float rounding ever
  /// invents or drops a hundredth).
  static int? parseMarkupPercent(String text) {
    final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(text.trim());
    if (match == null) return null;
    final whole = int.tryParse(match.group(1)!);
    if (whole == null) return null;
    final fractionText = match.group(2);
    final fraction = fractionText == null
        ? 0
        : int.parse(fractionText.padRight(2, '0'));
    return whole * 100 + fraction;
  }

  // ---------------------------------------------------------------------------
  // Recalculation inside a caller's transaction
  // ---------------------------------------------------------------------------

  /// Recomputes the selling price of one medicine from its current
  /// remaining stock. MUST be called inside the caller's transaction
  /// (the createSaleInTransaction precedent): it opens no transaction
  /// of its own and swallows nothing, so a failure aborts the whole
  /// stock change that triggered it.
  ///
  /// No-ops when: the medicine is override-flagged (manual price is
  /// protected), no stock remains (price is never zeroed on
  /// depletion), or the computed price equals the stored one.
  Future<void> recalculateInTransaction({
    required String pharmacyId,
    required String medicineId,
  }) async {
    final medicine =
        await (_db.select(_db.medicines)..where(
              (t) => t.id.equals(medicineId) & t.pharmacyId.equals(pharmacyId),
            ))
            .getSingleOrNull();
    if (medicine == null || medicine.sellingPriceIsOverride) return;
    final pharmacy = await (_db.select(_db.pharmacies)
          ..where((t) => t.id.equals(pharmacyId)))
        .getSingleOrNull();
    if (pharmacy == null) return;
    final batches =
        await (_db.select(_db.batches)..where(
              (t) =>
                  t.pharmacyId.equals(pharmacyId) &
                  t.medicineId.equals(medicineId) &
                  t.currentQuantity.isBiggerThanValue(0),
            ))
            .get();
    final computed = calculateSellingPriceStorage(
      [
        for (final batch in batches)
          (
            purchasePrice: batch.purchasePrice,
            currentQuantity: batch.currentQuantity,
          ),
      ],
      pharmacy.markupPercentX100,
    );
    if (computed == null || computed == medicine.sellingPrice) return;
    await (_db.update(_db.medicines)..where((t) => t.id.equals(medicineId)))
        .write(
          MedicinesCompanion(
            sellingPrice: Value(computed),
            updatedAt: Value(nowMs()),
          ),
        );
  }

  /// Recalculates every non-override medicine of the pharmacy. Used
  /// after a markup change, inside the settings-update transaction.
  Future<void> recalculateAllInTransaction(String pharmacyId) async {
    final automatic =
        await (_db.select(_db.medicines)..where(
              (t) =>
                  t.pharmacyId.equals(pharmacyId) &
                  t.sellingPriceIsOverride.equals(false),
            ))
            .get();
    for (final medicine in automatic) {
      await recalculateInTransaction(
        pharmacyId: pharmacyId,
        medicineId: medicine.id,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Manual override (Admin only)
  // ---------------------------------------------------------------------------

  /// Sets a manual selling-price override on a medicine.
  ///
  /// Authorization: [Permission.overrideMedicinePrice] (Admin only).
  /// [reason] is mandatory — a price that bypasses the formula must
  /// carry its justification into the audit trail (the audit payload
  /// formatter never displays it, per the payload-minimization rule).
  /// [newPriceStorage] is the exact storage (×100) price; it must be
  /// a positive, exact money value.
  ///
  /// The override survives every later stock change; it ends only
  /// through another override or [resumeAutomaticPricing].
  Future<void> overridePrice({
    required String actorId,
    required String medicineId,
    required int newPriceStorage,
    required String reason,
  }) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.overrideMedicinePrice,
    );
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw const BusinessLogicException(
        'A reason is required to override a medicine price.',
      );
    }
    final newPrice = ScaledValueConverter.storageToMoney(newPriceStorage);
    if (newPriceStorage <= 0 ||
        ScaledValueConverter.moneyToStorageExact(newPrice) !=
            newPriceStorage) {
      throw const ValidationException(
        'The override price must be a positive amount with at most '
        '2 decimal places.',
      );
    }
    await _db.transaction(() async {
      final medicine = await _medicineInPharmacy(
        actor.user.pharmacyId,
        medicineId,
      );
      final now = nowMs();
      await (_db.update(_db.medicines)..where((t) => t.id.equals(medicineId)))
          .write(
            MedicinesCompanion(
              sellingPrice: Value(newPriceStorage),
              sellingPriceIsOverride: const Value(true),
              updatedAt: Value(now),
            ),
          );
      await _auditDao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(actor.user.pharmacyId),
          actorId: Value(actor.user.id),
          action: const Value('medicine.price_overridden'),
          entityType: const Value('medicine'),
          entityId: Value(medicineId),
          newValues: Value(
            jsonEncode({
              'medicineName': medicine.name,
              'previousPrice': medicine.sellingPrice,
              'newPrice': newPriceStorage,
              'reason': trimmedReason,
            }),
          ),
          createdAt: Value(now),
        ),
      );
    });
  }

  /// Returns a medicine to automatic pricing: clears the override
  /// flag and immediately recalculates from the current remaining
  /// stock, in the same transaction. When no stock remains the price
  /// itself is unchanged (the depletion rule) — only the flag and
  /// the audit event change.
  Future<void> resumeAutomaticPricing({
    required String actorId,
    required String medicineId,
  }) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.overrideMedicinePrice,
    );
    await _db.transaction(() async {
      final medicine = await _medicineInPharmacy(
        actor.user.pharmacyId,
        medicineId,
      );
      final now = nowMs();
      await (_db.update(_db.medicines)..where((t) => t.id.equals(medicineId)))
          .write(
            MedicinesCompanion(
              sellingPriceIsOverride: const Value(false),
              updatedAt: Value(now),
            ),
          );
      await recalculateInTransaction(
        pharmacyId: actor.user.pharmacyId,
        medicineId: medicineId,
      );
      final updated = await _medicineInPharmacy(
        actor.user.pharmacyId,
        medicineId,
      );
      await _auditDao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(actor.user.pharmacyId),
          actorId: Value(actor.user.id),
          action: const Value('medicine.price_auto_resumed'),
          entityType: const Value('medicine'),
          entityId: Value(medicineId),
          newValues: Value(
            jsonEncode({
              'medicineName': medicine.name,
              'previousPrice': medicine.sellingPrice,
              'newPrice': updated.sellingPrice,
            }),
          ),
          createdAt: Value(now),
        ),
      );
    });
  }

  Future<Medicine> _medicineInPharmacy(
    String pharmacyId,
    String medicineId,
  ) async {
    final medicine =
        await (_db.select(_db.medicines)..where(
              (t) => t.id.equals(medicineId) & t.pharmacyId.equals(pharmacyId),
            ))
            .getSingleOrNull();
    if (medicine == null) {
      throw const NotFoundException('Medicine not found.');
    }
    return medicine;
  }
}

/// The result of a [PricingService.computePrice] call: everything a
/// price preview needs to show its working.
class PriceComputation {
  /// Total remaining quantity over the contributing batches
  /// (storage ×1000).
  final int totalQuantityStorage;

  /// Weighted-average unit cost (storage ×100), rounded half-up for
  /// display; the selling price itself is computed from the exact
  /// rational, not from this rounded value.
  final int weightedAverageCostStorage;

  /// The markup applied (hundredths of a percent; 3000 = 30.00%).
  final int markupPercentX100;

  /// The calculated selling price (storage ×100), rounded half-up.
  final int sellingPriceStorage;

  const PriceComputation({
    required this.totalQuantityStorage,
    required this.weightedAverageCostStorage,
    required this.markupPercentX100,
    required this.sellingPriceStorage,
  });
}
