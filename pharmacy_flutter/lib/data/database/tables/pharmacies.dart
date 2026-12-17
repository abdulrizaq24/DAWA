import 'package:drift/drift.dart';

class Pharmacies extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get licenseNumber => text().nullable()();
  TextColumn get address => text().nullable()();
  TextColumn get phone => text().nullable()();
  TextColumn get email => text().nullable()();
  TextColumn get country => text().withDefault(const Constant('Sudan'))();
  TextColumn get currency => text().withDefault(const Constant('SDG'))();
  TextColumn get timezone => text().nullable()();
  TextColumn get logoUrl => text().nullable()();

  /// Default selling-price markup in hundredths of a percent
  /// (Schema V4, Automatic Selling Price): 3000 = 30.00%. Applied by
  /// PricingService to the weighted-average unit purchase cost of a
  /// medicine's remaining stock. Stored ×100 so fractional percents
  /// (12.5% = 1250) stay exact integers.
  IntColumn get markupPercentX100 =>
      integer().withDefault(const Constant(3000))();

  /// Sales-PIN brute-force guard (Schema V5, Feature D): the count of
  /// consecutive failed PIN verifications for this pharmacy. Reset to
  /// 0 on every successful verification. The counter is pharmacy-wide
  /// because a PIN attempt does not name a user — the matching user
  /// is only known after a hash verifies.
  IntColumn get pinFailedAttempts =>
      integer().withDefault(const Constant(0))();

  /// Epoch milliseconds until which sales-PIN verification is locked
  /// for this pharmacy after too many consecutive failures (Schema
  /// V5, Feature D). Null when not locked.
  IntColumn get pinLockedUntil => integer().nullable()();
  IntColumn get createdAt => integer().withDefault(const Constant(0))();
  IntColumn get updatedAt => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}
