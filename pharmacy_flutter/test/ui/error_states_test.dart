import 'dart:async';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/constants/app_constants.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/medicine_dao.dart';
import 'package:pharmacy_flutter/data/daos/prescription_dao.dart';
import 'package:pharmacy_flutter/data/daos/purchase_dao.dart';
import 'package:pharmacy_flutter/data/daos/report_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/backup_service.dart';
import 'package:pharmacy_flutter/services/inventory_service.dart';
import 'package:pharmacy_flutter/services/user_management_service.dart';
import 'package:pharmacy_flutter/ui/backups/backups_page.dart';
import 'package:pharmacy_flutter/ui/dashboard/dashboard_page.dart';
import 'package:pharmacy_flutter/ui/inventory/inventory_page.dart';
import 'package:pharmacy_flutter/ui/medicines/medicines_page.dart';
import 'package:pharmacy_flutter/ui/prescriptions/prescriptions_page.dart';
import 'package:pharmacy_flutter/ui/purchases/purchases_page.dart';
import 'package:pharmacy_flutter/ui/reports/reports_page.dart';
import 'package:pharmacy_flutter/ui/shared/load_error_state.dart';
import 'package:pharmacy_flutter/ui/users/users_page.dart';

/// Phase E4 widget coverage: page-level load failures render the
/// shared localized error state (generic message + working Retry) —
/// never a crash, a raw exception string, an endless spinner, or
/// plausible-looking zero values (findings B-1, A-1, C-12, F-2, F-7).
///
/// Pages are pumped against a seeded in-memory database with the
/// failing source swapped for a toggleable double via provider
/// overrides, following the E3 harness in
/// `inventory_visibility_test.dart`.
class FakeReportDao extends ReportDao {
  FakeReportDao(super.db);
  bool fail = false;
  int summaryCalls = 0;

  @override
  Future<SalesFinancialSummary> getFinancialSummary(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
  }) {
    summaryCalls++;
    if (fail) return Future.error(StateError('report boom'));
    return super.getFinancialSummary(
      pharmacyId,
      startDate: startDate,
      endDate: endDate,
    );
  }

  @override
  Future<List<TopSellingMedicine>> getTopSellingMedicines(
    String pharmacyId, {
    int limit = 10,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    if (fail) return Future.error(StateError('report boom'));
    return super.getTopSellingMedicines(
      pharmacyId,
      limit: limit,
      startDate: startDate,
      endDate: endDate,
    );
  }
}

class FakeSaleDao extends SaleDao {
  FakeSaleDao(super.db);
  bool failWatch = false;

  @override
  Stream<List<SaleWithDetails>> watchAll(
    String pharmacyId, {
    DateTime? startDate,
    DateTime? endDate,
    SaleStatus? status,
  }) {
    if (failWatch) return Stream.error(StateError('sales stream boom'));
    return super.watchAll(
      pharmacyId,
      startDate: startDate,
      endDate: endDate,
      status: status,
    );
  }
}

class FakeBatchDao extends BatchDao {
  FakeBatchDao(super.db);
  bool failAllBatches = false;
  Completer<List<Batche>>? allBatchesGate;
  int allBatchesCalls = 0;

  @override
  Future<List<Batche>> getAllBatches(String pharmacyId) {
    allBatchesCalls++;
    final gate = allBatchesGate;
    if (gate != null) return gate.future;
    if (failAllBatches) return Future.error(StateError('batches boom'));
    return super.getAllBatches(pharmacyId);
  }
}

class FakeInventoryService implements IInventoryService {
  bool failExpiring = false;

  // C-11: createBatch joined the interface with the first-batch
  // flow; this fake never exercises it.
  @override
  Future<void> createBatch({
    required String pharmacyId,
    required String medicineId,
    required String batchNumber,
    required String expiryDate,
    required double quantity,
    required double purchasePrice,
    required String userId,
  }) async {}

  @override
  Future<void> correctBatchExpiryDate({
    required String pharmacyId,
    required String batchId,
    required String newExpiryDate,
    required String reason,
    required String userId,
  }) async {}

  @override
  Future<void> adjustStock({
    required String pharmacyId,
    required String medicineId,
    required String batchId,
    required double newPhysicalQuantity,
    required InventoryTransactionType type,
    required String reason,
    required String userId,
  }) async {}

  @override
  Future<List<LowStockMedicine>> getLowStockMedicines(
    String pharmacyId,
  ) async => const [];

  @override
  Future<List<Batche>> getExpiringBatches(
    String pharmacyId, {
    int daysThreshold = expiringSoonThresholdDays,
  }) => failExpiring
      ? Future.error(StateError('expiring boom'))
      : Future.value(const []);

  @override
  Future<List<Batche>> getExpiredBatches(String pharmacyId) async => const [];
}

class FakeMedicineDao extends MedicineDao {
  FakeMedicineDao(super.db);
  bool failWatch = false;

  @override
  Stream<List<MedicineWithCategory>> watchAll(
    String pharmacyId, {
    String? categoryId,
    String? searchQuery,
    bool activeOnly = true,
  }) {
    if (failWatch) {
      return Stream.error(StateError('medicines stream boom'));
    }
    return super.watchAll(
      pharmacyId,
      categoryId: categoryId,
      searchQuery: searchQuery,
      activeOnly: activeOnly,
    );
  }
}

class FakePurchaseDao extends PurchaseDao {
  FakePurchaseDao(super.db);
  bool failWatch = false;

  @override
  Stream<List<PurchaseWithDetails>> watchAll(
    String pharmacyId, {
    PurchaseStatus? status,
  }) {
    if (failWatch) return Stream.error(StateError('po stream boom'));
    return super.watchAll(pharmacyId, status: status);
  }
}

class FakePrescriptionDao extends PrescriptionDao {
  FakePrescriptionDao(super.db);
  bool failWatch = false;

  @override
  Stream<List<PrescriptionWithDetails>> watchAll(
    String pharmacyId, {
    PrescriptionStatus? status,
  }) {
    if (failWatch) return Stream.error(StateError('rx stream boom'));
    return super.watchAll(pharmacyId, status: status);
  }
}

class FakeUserManagementService extends UserManagementService {
  FakeUserManagementService(AppDatabase db)
    : super(db, AuthDao(db), AuditDao(db));
  bool fail = true;
  int calls = 0;

  @override
  Future<List<ManagedUser>> listUsers(String actorId) {
    calls++;
    if (fail) {
      // The page creates this future in initState, before its
      // FutureBuilder subscribes; ignore() keeps the test zone from
      // reporting the (handled) error as unhandled while still
      // delivering it to the builder.
      final future = Future<List<ManagedUser>>.error(StateError('users boom'));
      future.ignore();
      return future;
    }
    return Future.value(const []);
  }
}

class FakeBackupService extends BackupService {
  FakeBackupService(AppDatabase db)
    : super(
        db: db,
        authz: AuthorizationService(AuthDao(db)),
        auditDao: AuditDao(db),
      );
  bool fail = true;
  int historyCalls = 0;

  @override
  bool get isSupported => true;

  @override
  Future<BackupConfig> getConfig() async =>
      const BackupConfig(directoryPath: '');

  @override
  Future<List<BackupHistoryEntry>> listHistory({required String actorId}) {
    historyCalls++;
    if (fail) {
      // See FakeUserManagementService.listUsers for why ignore() is
      // attached: the error is handled by the page's FutureBuilder.
      final future = Future<List<BackupHistoryEntry>>.error(
        StateError('history boom'),
      );
      future.ignore();
      return future;
    }
    return Future.value(const []);
  }
}

/// An [AuthNotifier] pinned to a fixed signed-in state, for pages
/// whose loads require a current user (Users, Backups).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-ui';
  const categoryId = 'cat-ui';

  late AppDatabase db;

  // -------------------------------------------------------------------
  // Harness
  // -------------------------------------------------------------------

  String plusDays(int days) =>
      PharmacyTime.expiryDatePlusDays(PharmacyTime.todayExpiryString(), days);

  Future<void> addMedicine({
    required String id,
    required String name,
    required double reorderLevel,
  }) {
    return db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: const drift.Value(categoryId),
            name: drift.Value(name),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(100)),
            reorderLevel: drift.Value(
              ScaledValueConverter.quantityToStorage(reorderLevel),
            ),
          ),
        );
  }

  Future<void> addBatch({
    required String medicineId,
    required String batchNumber,
    required double quantity,
    required String expiryDate,
  }) {
    return db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: drift.Value('batch-$batchNumber'),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: drift.Value(medicineId),
            batchNumber: drift.Value(batchNumber),
            expiryDate: drift.Value(expiryDate),
            purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(70)),
            receivedQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(quantity),
            ),
            currentQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(quantity),
            ),
          ),
        );
  }

  /// Seeds an admin role + user and returns the fixed auth override
  /// pinning that user as signed in.
  Future<Override> seedAdminAuth() async {
    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-admin'),
            name: drift.Value(RoleName.admin),
          ),
        );
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value('user-admin'),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-admin'),
            name: drift.Value('Admin'),
            username: drift.Value('admin'),
            passwordHash: drift.Value('hash'),
          ),
        );
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    final user = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();
    return authStateProvider.overrideWith(
      (ref) => FixedAuthNotifier(
        ref,
        AuthState(currentUser: user, currentPharmacy: pharmacy),
      ),
    );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('UI Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Widget app({required List<Override> overrides, required Widget home}) {
    return ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: home,
      ),
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    required List<Override> overrides,
    required Widget home,
    Size size = const Size(1280, 800),
    double? textScaleFactor,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    if (textScaleFactor != null) {
      // The test font's glyphs are far wider than production fonts;
      // some pages' fixed header rows (Medicines) overflow at test
      // sizes although they fit on device. Scaling text in the
      // harness compensates for the font, not for a layout bug —
      // responsive layout is Phase E8 scope, not E4.
      tester.platformDispatcher.textScaleFactorTestValue = textScaleFactor;
      addTearDown(
        () => tester.platformDispatcher.clearTextScaleFactorTestValue(),
      );
    }
    await tester.pumpWidget(app(overrides: overrides, home: home));
    await settle(tester);
  }

  /// Unmounts the page and flushes drift's stream-query cleanup
  /// timer inside the test body (see the E3 harness for why).
  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  // -------------------------------------------------------------------
  // Reports (B-1)
  // -------------------------------------------------------------------

  testWidgets('reports: failed load is an error state, retry recovers', (
    tester,
  ) async {
    final reportDao = FakeReportDao(db)..fail = true;
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        reportDaoProvider.overrideWithValue(reportDao),
      ],
      home: const ReportsPage(),
    );

    // Error state, not the pre-E4 crash on snap.data!, and no metric
    // cards presenting zero figures as results.
    expect(find.byType(LoadErrorState), findsOneWidget);
    // C-5.9: the first KPI card's label key is 'netSales' ("Net
    // Sales", the workbook's term) — the pin follows the label.
    expect(find.text('Net Sales'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    expect(tester.takeException(), isNull);

    reportDao.fail = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(find.byType(LoadErrorState), findsNothing);
    expect(find.text('Net Sales'), findsOneWidget);
    // Successful-but-empty keeps its own empty presentation.
    // Phase E7: the page now has several sections (payments,
    // transactions, …) and each shows the empty text — the E4
    // assertion's meaning is "the empty presentation is shown",
    // no longer "exactly one widget carries it".
    expect(find.text('No transactions yet.'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('reports: successful empty data is not an error state', (
    tester,
  ) async {
    await pumpPage(
      tester,
      overrides: [databaseProvider.overrideWithValue(db)],
      home: const ReportsPage(),
    );

    expect(find.byType(LoadErrorState), findsNothing);
    expect(find.text('Net Sales'), findsOneWidget);
    // Phase E7: multiple sections share the empty text (see above).
    expect(find.text('No transactions yet.'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Dashboard (A-1)
  // -------------------------------------------------------------------

  testWidgets('dashboard: failed stats are an error state, never zeros', (
    tester,
  ) async {
    final reportDao = FakeReportDao(db)..fail = true;
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        reportDaoProvider.overrideWithValue(reportDao),
      ],
      home: const DashboardPage(),
    );

    expect(find.byType(LoadErrorState), findsOneWidget);
    // The stat cards are absent entirely — no 0-revenue card.
    expect(find.text("Today's Sales"), findsNothing);
    expect(tester.takeException(), isNull);

    reportDao.fail = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(find.byType(LoadErrorState), findsNothing);
    expect(find.text("Today's Sales"), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('dashboard: recent sales stream error is not a spinner', (
    tester,
  ) async {
    final saleDao = FakeSaleDao(db)..failWatch = true;
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        saleDaoProvider.overrideWithValue(saleDao),
      ],
      home: const DashboardPage(),
    );

    // Stats succeed; only the Recent Sales stream is in error.
    // C-5.1: BOTH panels that consume the stream (Sales Overview and
    // Recent Transactions) show the error state, hence two.
    expect(find.text("Today's Sales"), findsOneWidget);
    expect(find.byType(LoadErrorState), findsNWidgets(2));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);

    saleDao.failWatch = false;
    await tester.tap(find.text('Retry').first);
    await settle(tester);

    expect(find.byType(LoadErrorState), findsNothing);
    expect(find.text('No sales transactions yet.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('dashboard: empty recent sales keeps its empty state', (
    tester,
  ) async {
    await pumpPage(
      tester,
      overrides: [databaseProvider.overrideWithValue(db)],
      home: const DashboardPage(),
    );

    expect(find.byType(LoadErrorState), findsNothing);
    expect(find.text("Today's Sales"), findsOneWidget);
    expect(find.text('No sales transactions yet.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Inventory (C-12)
  // -------------------------------------------------------------------

  testWidgets('inventory: failed batches load is an error state', (
    tester,
  ) async {
    await addMedicine(id: 'med-c', name: 'Ibuprofen 200mg', reorderLevel: 1);
    await addBatch(
      medicineId: 'med-c',
      batchNumber: 'EXP-002',
      quantity: 7,
      expiryDate: plusDays(-1),
    );
    await addBatch(
      medicineId: 'med-c',
      batchNumber: 'OK-002',
      quantity: 5,
      expiryDate: plusDays(365),
    );
    final batchDao = FakeBatchDao(db)..failAllBatches = true;
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        batchDaoProvider.overrideWithValue(batchDao),
      ],
      home: const InventoryPage(initialTab: InventoryTab.batches),
    );

    expect(find.byType(LoadErrorState), findsOneWidget);
    expect(find.textContaining('Total Stock'), findsNothing);
    expect(tester.takeException(), isNull);

    batchDao.failAllBatches = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(find.byType(LoadErrorState), findsNothing);
    // The E3 split still renders from the grouped load: 5 usable +
    // 7 expired = 12 physical.
    expect(find.textContaining('Usable Stock: 5'), findsWidgets);
    expect(find.textContaining('Total Stock: 12'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('inventory: loading rows never present zero totals', (
    tester,
  ) async {
    await addMedicine(id: 'med-c', name: 'Ibuprofen 200mg', reorderLevel: 1);
    await addBatch(
      medicineId: 'med-c',
      batchNumber: 'OK-002',
      quantity: 5,
      expiryDate: plusDays(365),
    );
    final gate = Completer<List<Batche>>();
    final batchDao = FakeBatchDao(db)..allBatchesGate = gate;
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        batchDaoProvider.overrideWithValue(batchDao),
      ],
      home: const InventoryPage(initialTab: InventoryTab.batches),
    );

    // The medicines stream has emitted (the row header is visible)
    // but the batches load is still gated: no totals of any kind —
    // above all not the pre-E4 'Total Stock: 0'.
    expect(find.text('Ibuprofen 200mg'), findsWidgets);
    expect(find.textContaining('Total Stock'), findsNothing);
    expect(find.textContaining('Usable Stock'), findsNothing);
    expect(tester.takeException(), isNull);

    gate.complete(const []);
    await settle(tester);
    await disposePage(tester);
  });

  testWidgets('inventory: expiring error is never the all-clear state', (
    tester,
  ) async {
    final inventoryService = FakeInventoryService()..failExpiring = true;
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        inventoryServiceProvider.overrideWithValue(inventoryService),
      ],
      home: const InventoryPage(initialTab: InventoryTab.expiring),
    );

    expect(find.byType(LoadErrorState), findsOneWidget);
    expect(
      // Phase E6 disclosed change: the all-clear text now comes from
      // the existing safeNoExpiring key instead of the old hardcoded
      // literal with slightly different wording.
      find.text('All clear! No medicines expiring soon.'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);

    inventoryService.failExpiring = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(find.byType(LoadErrorState), findsNothing);
    expect(find.text('All clear! No medicines expiring soon.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Stream error branches (F-2)
  // -------------------------------------------------------------------

  testWidgets('medicines: list stream error state with working retry', (
    tester,
  ) async {
    final medicineDao = FakeMedicineDao(db)..failWatch = true;
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        medicineDaoProvider.overrideWithValue(medicineDao),
      ],
      home: const MedicinesPage(),
      size: const Size(1920, 1080),
      textScaleFactor: 0.85,
    );

    expect(find.byType(LoadErrorState), findsOneWidget);
    // The raw exception text is gone from the UI.
    expect(find.textContaining('medicines stream boom'), findsNothing);
    expect(tester.takeException(), isNull);

    medicineDao.failWatch = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(find.byType(LoadErrorState), findsNothing);
    expect(find.text('No medicines found.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('purchases: PO stream error state with working retry', (
    tester,
  ) async {
    final purchaseDao = FakePurchaseDao(db)..failWatch = true;
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        purchaseDaoProvider.overrideWithValue(purchaseDao),
      ],
      home: const PurchasesPage(),
    );

    expect(find.byType(LoadErrorState), findsOneWidget);
    expect(tester.takeException(), isNull);

    purchaseDao.failWatch = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(find.byType(LoadErrorState), findsNothing);
    // Phase E6 disclosed change: the empty state now renders the
    // localized noPurchases key instead of the old hardcoded
    // Indonesian literal.
    expect(find.text('No purchase orders yet.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('prescriptions: list stream error state with working retry', (
    tester,
  ) async {
    final prescriptionDao = FakePrescriptionDao(db)..failWatch = true;
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        prescriptionDaoProvider.overrideWithValue(prescriptionDao),
      ],
      home: const PrescriptionsPage(),
    );

    expect(find.byType(LoadErrorState), findsOneWidget);
    expect(tester.takeException(), isNull);

    prescriptionDao.failWatch = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(find.byType(LoadErrorState), findsNothing);
    expect(find.text('No prescription records yet.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Retry standardization (F-7)
  // -------------------------------------------------------------------

  testWidgets('users: error branch retry reloads the list', (tester) async {
    final authOverride = await seedAdminAuth();
    final service = FakeUserManagementService(db);
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        authOverride,
        userManagementServiceProvider.overrideWithValue(service),
      ],
      home: const UsersPage(),
    );

    expect(find.text('Retry'), findsOneWidget);
    expect(service.calls, 1);
    expect(tester.takeException(), isNull);

    service.fail = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(service.calls, 2);
    expect(find.text('No users found.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('backups: error branch retry reloads the history', (
    tester,
  ) async {
    final authOverride = await seedAdminAuth();
    final service = FakeBackupService(db);
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        authOverride,
        backupServiceProvider.overrideWithValue(service),
      ],
      home: const BackupsPage(),
    );

    expect(find.text('Retry'), findsOneWidget);
    expect(service.historyCalls, 1);
    expect(tester.takeException(), isNull);

    service.fail = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(service.historyCalls, 2);
    expect(find.text('No backups yet.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
