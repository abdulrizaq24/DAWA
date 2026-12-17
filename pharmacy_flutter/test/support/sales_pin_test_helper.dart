import 'package:drift/drift.dart';
import 'package:pharmacy_flutter/core/utils/password_hasher.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/services/sales_pin_service.dart';

/// Test support for Feature D (sales-PIN authorization).
///
/// Since SaleService.createSale and
/// PrescriptionService.dispensePrescription derive the sale's
/// attribution from the verified sales PIN, fixtures that sell or
/// dispense must first give the selling user a PIN. [setPin] does
/// that through the real [SalesPinService] (self-administration:
/// the fixture user sets their own PIN, which the service allows),
/// and call sites then pass the returned PIN as `salesPin:`.
///
/// PINs are per-user: when two users of the same pharmacy both sell
/// in one fixture, give them DISTINCT PINs (e.g. '1234' and '5678')
/// so verification attributes each sale to the intended user.
abstract final class SalesPinTestHelper {
  /// The PIN most fixtures use for their (single) selling user.
  static const String defaultPin = '1234';

  /// A PIN no fixture user holds — for negative tests that expect
  /// PIN verification to fail generically.
  static const String unmatchedPin = '0000';

  /// A second, distinct PIN for fixtures where two users of the
  /// same pharmacy both sell (see the class doc on attribution).
  static const String secondPin = '5678';

  /// Sets [pin] as the sales PIN of [userId] in setUp and returns
  /// it; call sites then pass the same value as `salesPin:`.
  static Future<String> setPin(
    AppDatabase db,
    String userId, {
    String pin = defaultPin,
  }) async {
    await SalesPinService(
      db,
      AuthDao(db),
      AuditDao(db),
    ).setSalesPin(actorId: userId, targetUserId: userId, pin: pin);
    return pin;
  }

  /// Writes the bcrypt hash of [pin] directly, WITHOUT the
  /// service's `user.sales_pin_set` audit row. Only for fixtures
  /// that assert on the audit table's TOTAL row count (their
  /// baseline must stay empty); verification at sale time still
  /// goes through the real [SalesPinService].
  static Future<String> setPinDirect(
    AppDatabase db,
    String userId, {
    String pin = defaultPin,
  }) async {
    final hash = const BcryptPasswordHasher().hash(pin);
    await (db.update(db.users)..where((t) => t.id.equals(userId))).write(
      UsersCompanion(salesPinHash: Value(hash)),
    );
    return pin;
  }
}
