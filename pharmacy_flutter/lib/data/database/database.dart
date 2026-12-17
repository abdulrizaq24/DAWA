import 'package:drift/drift.dart';

import '../../domain/enums/app_enums.dart';
import 'connection.dart';
import 'tables/audit_logs.dart';
import 'tables/batches.dart';
import 'tables/categories.dart';
import 'tables/inventory_transactions.dart';
import 'tables/medicine_packages.dart';
import 'tables/medicines.dart';
import 'tables/patients.dart';
import 'tables/payments.dart';
import 'tables/pharmacies.dart';
import 'tables/prescription_items.dart';
import 'tables/prescriptions.dart';
import 'tables/purchase_items.dart';
import 'tables/purchase_receipt_items.dart';
import 'tables/purchase_receipts.dart';
import 'tables/purchases.dart';
import 'tables/roles.dart';
import 'tables/sale_item_batches.dart';
import 'tables/sale_idempotency.dart';
import 'tables/sale_items.dart';
import 'tables/sales.dart';
import 'tables/suppliers.dart';
import 'tables/users.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    Pharmacies,
    Roles,
    Users,
    Categories,
    Medicines,
    MedicinePackages,
    Batches,
    Suppliers,
    Purchases,
    PurchaseItems,
    PurchaseReceipts,
    PurchaseReceiptItems,
    Patients,
    Prescriptions,
    PrescriptionItems,
    Sales,
    SaleItems,
    SaleItemBatches,
    SaleIdempotency,
    Payments,
    InventoryTransactions,
    AuditLogs,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? openConnection());

  @override
  int get schemaVersion => 5;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
    },
    // Supported upgrades are stepwise and additive only:
    //
    // - V2 → V3 (Completion Phase A) adds `patients.is_active`
    //   (default true) and nothing else; every existing patient
    //   stays active.
    // - V3 → V4 (Automatic Selling Price, Option A) adds exactly two
    //   columns: `pharmacies.markup_percent_x100` (default 3000 =
    //   30.00%) and `medicines.selling_price_is_override` (column
    //   default false), then flags every pre-existing medicine as an
    //   override — every price stored before automatic pricing
    //   existed was entered by hand and must be preserved verbatim.
    // - V4 → V5 (Features C + D) adds exactly four columns:
    //   `users.avatar_path` (nullable; profile photo relative path),
    //   `users.sales_pin_hash` (nullable; bcrypt hash of the sales
    //   PIN), `pharmacies.pin_failed_attempts` (default 0) and
    //   `pharmacies.pin_locked_until` (nullable). Every existing
    //   user simply has no photo and no PIN yet; every pharmacy
    //   starts with a clean PIN failure counter.
    //
    // A V2 database opened by V5 code chains through every step.
    // Any other version combination remains unsupported — a database
    // file from the retired V1 architecture (or an unknown future
    // version) must not be upgraded in place.
    onUpgrade: (Migrator m, int from, int to) async {
      if (to == 5 && from == 2) {
        await m.addColumn(patients, patients.isActive);
        await _addPricingColumns(m);
        await _addProfileAndPinColumns(m);
        return;
      }
      if (to == 5 && from == 3) {
        await _addPricingColumns(m);
        await _addProfileAndPinColumns(m);
        return;
      }
      if (to == 5 && from == 4) {
        await _addProfileAndPinColumns(m);
        return;
      }
      throw StateError(
        'Unsupported database upgrade from v$from to v$to: the only '
        'supported upgrades are V2 to V5 (through V3 and V4), V3 to '
        'V5 (through V4), and V4 to V5.',
      );
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON;');
    },
  );

  /// The V3 → V4 step (Automatic Selling Price, Option A): adds the
  /// two pricing columns, then marks every medicine that already
  /// exists as a manual override. The UPDATE runs after both
  /// addColumn calls so the new column exists; it deliberately has
  /// no WHERE clause — at migration time every stored price is a
  /// hand-entered price, and the approved semantics preserve all of
  /// them until an Admin explicitly returns a medicine to automatic
  /// pricing.
  Future<void> _addPricingColumns(Migrator m) async {
    await m.addColumn(pharmacies, pharmacies.markupPercentX100);
    await m.addColumn(medicines, medicines.sellingPriceIsOverride);
    await customStatement(
      'UPDATE medicines SET selling_price_is_override = 1',
    );
  }

  /// The V4 → V5 step (Features C + D): profile-photo path and
  /// sales-PIN hash on users, plus the pharmacy-wide PIN brute-force
  /// counter/lockout on pharmacies. Purely additive; no data rewrite
  /// is needed because every new column is nullable or defaulted.
  Future<void> _addProfileAndPinColumns(Migrator m) async {
    await m.addColumn(users, users.avatarPath);
    await m.addColumn(users, users.salesPinHash);
    await m.addColumn(pharmacies, pharmacies.pinFailedAttempts);
    await m.addColumn(pharmacies, pharmacies.pinLockedUntil);
  }
}
