import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/app/theme.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/inventory/inventory_page.dart';

/// An [AuthNotifier] pinned to a fixed signed-in state (the
/// inventory_expiry_dialog_test harness pattern).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

/// C-5.8 widget coverage: the Inventory & Stock visual redesign —
/// pastel medicine tiles and the usable/total/expired subtitle on
/// tab 1, expansion with its role-gated batch actions, the five
/// icon tabs and their seeded content, the F-13 search behaviour,
/// and overflow at desktop and narrow sizes.
///
/// Seeded relative to the PHARMACY calendar (Africa/Khartoum), like
/// inventory_visibility_test.dart.
void main() {
  const pharmacyId = 'ph-c58';
  const categoryId = 'cat-c58';
  const adminId = 'user-admin-c58';
  const pharmacistId = 'user-pharm-c58';

  late AppDatabase db;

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
    required String id,
    required String medicineId,
    required String batchNumber,
    required double quantity,
    required String expiryDate,
  }) {
    return db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: drift.Value(id),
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

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('UI Pharmacy C58'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);

    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-admin-c58'),
            name: drift.Value(RoleName.admin),
          ),
        );
    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-pharm-c58'),
            name: drift.Value(RoleName.pharmacist),
          ),
        );
    Future<void> seedUser(String id, String roleId) => db
        .into(db.users)
        .insert(
          UsersCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            roleId: drift.Value(roleId),
            name: drift.Value(id),
            username: drift.Value(id),
            passwordHash: const drift.Value('hash'),
          ),
        );
    await seedUser(adminId, 'role-admin-c58');
    await seedUser(pharmacistId, 'role-pharm-c58');

    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );

    // A: mixed expired + usable stock (usable 5, total 12, expired 7).
    await addMedicine(id: 'med-a', name: 'Amoxicillin 500mg', reorderLevel: 5);
    await addBatch(
      id: 'batch-exp-a',
      medicineId: 'med-a',
      batchNumber: 'EXP-A',
      quantity: 7,
      expiryDate: plusDays(-1),
    );
    await addBatch(
      id: 'batch-ok-a',
      medicineId: 'med-a',
      batchNumber: 'OK-A',
      quantity: 5,
      expiryDate: plusDays(365),
    );
    // B: expiring soon, and below its reorder level (low stock).
    await addMedicine(id: 'med-b', name: 'Paracetamol 500mg', reorderLevel: 10);
    await addBatch(
      id: 'batch-soon-b',
      medicineId: 'med-b',
      batchNumber: 'SOON-B',
      quantity: 3,
      expiryDate: plusDays(30),
    );
    // C: comfortably stocked; appears on tab 1 only.
    await addMedicine(id: 'med-c', name: 'Cetirizine 10mg', reorderLevel: 1);
    await addBatch(
      id: 'batch-ok-c',
      medicineId: 'med-c',
      batchNumber: 'OK-C',
      quantity: 50,
      expiryDate: plusDays(365),
    );

    // One audit-trail mutation against medicine A's expired batch.
    await db
        .into(db.inventoryTransactions)
        .insert(
          InventoryTransactionsCompanion(
            id: const drift.Value('tx-c58-1'),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: const drift.Value('med-a'),
            batchId: const drift.Value('batch-exp-a'),
            transactionType: const drift.Value(
              InventoryTransactionType.adjustment,
            ),
            quantity: drift.Value(ScaledValueConverter.quantityToStorage(5)),
            referenceType: const drift.Value(ReferenceType.adjustment),
            reason: const drift.Value('Cycle count'),
            createdById: const drift.Value(adminId),
            createdAt: const drift.Value(1700000000000),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<Override> authOverrideFor(String userId) async {
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    final user = await (db.select(
      db.users,
    )..where((t) => t.id.equals(userId))).getSingle();
    return authStateProvider.overrideWith(
      (ref) => FixedAuthNotifier(
        ref,
        AuthState(currentUser: user, currentPharmacy: pharmacy),
      ),
    );
  }

  Future<void> settle(WidgetTester tester, [int rounds = 15]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    String userId = adminId,
    InventoryTab tab = InventoryTab.batches,
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          await authOverrideFor(userId),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: InventoryPage(initialTab: tab),
        ),
      ),
    );
    await settle(tester, 25);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets(
    'tab 1 tile: pastel leading tile and usable/total/expired subtitle',
    (tester) async {
      await pumpPage(tester);

      final tile = find.ancestor(
        of: find.text('Amoxicillin 500mg'),
        matching: find.byType(ExpansionTile),
      );
      expect(tile, findsOneWidget);
      // The pastel medication tile leads the row.
      expect(
        find.descendant(
          of: tile,
          matching: find.byIcon(Icons.medication_outlined),
        ),
        findsOneWidget,
      );
      // The expanded row takes the mint wash.
      expect(
        tester.widget<ExpansionTile>(tile).backgroundColor,
        AppColors.lightEmerald,
      );
      // The E3 usable/total split, computed from the seeded batches
      // (scoped to this tile: 'Usable Stock: 5' alone would also
      // match Cetirizine's 'Usable Stock: 50').
      expect(
        find.descendant(
          of: tile,
          matching: find.textContaining('Usable Stock: 5 Strip'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: tile,
          matching: find.textContaining('Total Stock: 12'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: tile,
          matching: find.textContaining('Reorder Level: 5'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: tile,
          matching: find.textContaining('Expired Stock: 7'),
        ),
        findsOneWidget,
      );

      await disposePage(tester);
    },
  );

  testWidgets('expansion reveals batch rows; expiry action is Admin-only', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(find.text('Amoxicillin 500mg'));
    await settle(tester);

    expect(find.textContaining('EXP-A'), findsWidgets);
    expect(find.textContaining('OK-A'), findsWidgets);
    expect(find.byIcon(Icons.edit_note), findsNWidgets(2));
    // Admin sees the expiry-correction action on both batch rows.
    expect(find.byIcon(Icons.event_repeat_outlined), findsNWidgets(2));

    await disposePage(tester);
  });

  testWidgets('pharmacist sees adjust but never the expiry action', (
    tester,
  ) async {
    await pumpPage(tester, userId: pharmacistId);
    await tester.tap(find.text('Amoxicillin 500mg'));
    await settle(tester);

    expect(find.byIcon(Icons.edit_note), findsNWidgets(2));
    expect(find.byIcon(Icons.event_repeat_outlined), findsNothing);

    await disposePage(tester);
  });

  testWidgets('five icon tabs are present and switchable', (tester) async {
    await pumpPage(tester);

    for (final icon in [
      Icons.layers_outlined,
      Icons.calendar_month_outlined,
      Icons.timer_off_outlined,
      Icons.warning_amber_outlined,
      Icons.show_chart,
    ]) {
      expect(find.byIcon(icon), findsOneWidget);
    }
    expect(find.text('Batches & Stock List'), findsOneWidget);
    expect(find.text('Expiring Soon (<60 days)'), findsOneWidget);
    expect(find.text('Expired Batches'), findsOneWidget);
    expect(find.text('Low Stock'), findsOneWidget);
    expect(find.text('Stock Mutation Audit Trail'), findsOneWidget);

    // Switch to the audit tab by tapping its label.
    final auditTab = find.text('Stock Mutation Audit Trail');
    await tester.ensureVisible(auditTab);
    await tester.tap(auditTab);
    await settle(tester);
    expect(find.textContaining('Cycle count'), findsOneWidget);
    expect(
      find.textContaining('Amoxicillin 500mg (Batch: EXP-A)'),
      findsOneWidget,
    );

    await disposePage(tester);
  });

  testWidgets('expiring tab shows the seeded expiring batch', (tester) async {
    await pumpPage(tester, tab: InventoryTab.expiring);

    expect(find.text('Paracetamol 500mg'), findsWidgets);
    expect(find.textContaining('SOON-B'), findsWidgets);
    expect(find.textContaining('30 day(s) remaining'), findsWidgets);

    await disposePage(tester);
  });

  testWidgets('expired tab shows the seeded expired batch', (tester) async {
    await pumpPage(tester, tab: InventoryTab.expired);

    expect(find.text('Amoxicillin 500mg'), findsWidgets);
    expect(find.textContaining('EXP-A'), findsWidgets);

    await disposePage(tester);
  });

  testWidgets('low stock tab lists usable-stock shortages only', (
    tester,
  ) async {
    await pumpPage(tester, tab: InventoryTab.lowStock);

    // Paracetamol: usable 3 <= reorder 10. Amoxicillin: usable 5
    // <= reorder 5 (its expired 7 do not count). Cetirizine: 50 > 1.
    expect(find.text('Paracetamol 500mg'), findsWidgets);
    expect(find.text('Amoxicillin 500mg'), findsWidgets);
    expect(find.text('Cetirizine 10mg'), findsNothing);

    await disposePage(tester);
  });

  testWidgets('audit tab shows the seeded mutation', (tester) async {
    await pumpPage(tester, tab: InventoryTab.audit);

    expect(
      find.textContaining('Amoxicillin 500mg (Batch: EXP-A)'),
      findsOneWidget,
    );
    expect(find.textContaining('Cycle count'), findsOneWidget);
    expect(find.text('+5'), findsOneWidget);

    await disposePage(tester);
  });

  testWidgets('search filters tiles by name fragment and clear restores', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(find.text('Paracetamol 500mg'), findsOneWidget);
    expect(find.text('Amoxicillin 500mg'), findsOneWidget);

    final field = find.byKey(const Key('inventoryBatchSearch'));
    await tester.enterText(field, 'amox');
    await settle(tester);
    expect(find.text('Amoxicillin 500mg'), findsOneWidget);
    expect(find.text('Paracetamol 500mg'), findsNothing);

    await tester.tap(
      find.descendant(of: field, matching: find.byTooltip('Clear')),
    );
    await settle(tester);
    expect(find.text('Paracetamol 500mg'), findsOneWidget);
    expect(find.text('Amoxicillin 500mg'), findsOneWidget);

    await disposePage(tester);
  });

  testWidgets('no overflow at 900x600 and 1280x800', (tester) async {
    await pumpPage(tester, size: const Size(900, 600));
    expect(tester.takeException(), isNull);
    await disposePage(tester);

    await pumpPage(tester, size: const Size(1280, 800));
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('tab bar remains usable at 640 width', (tester) async {
    await pumpPage(tester, size: const Size(640, 800));
    expect(tester.takeException(), isNull);
    // The first tab is always reachable; the scrollable bar keeps
    // its icons in the tree even when later tabs are off-screen.
    expect(find.byIcon(Icons.layers_outlined), findsOneWidget);
    expect(find.text('Amoxicillin 500mg'), findsOneWidget);

    await disposePage(tester);
  });
}
