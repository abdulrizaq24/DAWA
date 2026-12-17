import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/inventory/inventory_page.dart';
import 'package:pharmacy_flutter/ui/medicines/medicines_page.dart';

/// C-11 Medicines & Categories stock actions coverage.
///
/// The three row actions (Edit Stock / Add Stock / Delete Stock)
/// all run through the shared adjust-stock dialog and
/// InventoryService.adjustStock — these tests drive the real page,
/// the real dialog and the real service against a seeded in-memory
/// database, then assert the batch row, the inventory ledger rows
/// and the on-screen stock pill. Harness follows the C-5.3 pattern.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-c11';
  const catId = 'cat-c11';

  late AppDatabase db;

  Future<void> seedMedicine(String id, String name) async {
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: const drift.Value(catId),
            name: drift.Value(name),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(100)),
            reorderLevel: drift.Value(
              ScaledValueConverter.quantityToStorage(0),
            ),
          ),
        );
  }

  Future<void> seedBatch(
    String id,
    String medicineId,
    double quantity, {
    String expiry = '2027-06-01',
  }) async {
    await db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: drift.Value(medicineId),
            batchNumber: drift.Value('B-$id'),
            expiryDate: drift.Value(expiry),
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
            name: drift.Value('C11 Pharmacy'),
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
            id: drift.Value(catId),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );
    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-admin'),
            name: drift.Value(RoleName.admin),
          ),
        );
    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-pharmacist'),
            name: drift.Value(RoleName.pharmacist),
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
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value('user-pharmacist'),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-pharmacist'),
            name: drift.Value('Pharmacist'),
            username: drift.Value('pharm'),
            passwordHash: drift.Value('hash'),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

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
    String userId = 'user-admin',
  }) async {
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    final user = await (db.select(
      db.users,
    )..where((t) => t.id.equals(userId))).getSingle();
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          authStateProvider.overrideWith(
            (ref) => FixedAuthNotifier(
              ref,
              AuthState(currentUser: user, currentPharmacy: pharmacy),
            ),
          ),
        ],
        child: const MaterialApp(
          locale: Locale('en'),
          supportedLocales: [Locale('en'), Locale('ar')],
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: MedicinesPage(),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<double> batchQty(String batchId) async {
    final batch = await (db.select(
      db.batches,
    )..where((t) => t.id.equals(batchId))).getSingle();
    return ScaledValueConverter.storageToQuantity(batch.currentQuantity);
  }

  Future<List<InventoryTransaction>> ledger() =>
      db.select(db.inventoryTransactions).get();

  Future<void> fillReason(WidgetTester tester, String reason) async {
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Adjustment Reason *'),
      reason,
    );
  }

  testWidgets('stock actions are offered to Admin and Pharmacist', (
    tester,
  ) async {
    await seedMedicine('med-1', 'Solo Med');
    await seedBatch('b1', 'med-1', 10);
    await pumpPage(tester);
    expect(find.byTooltip('Edit Stock'), findsOneWidget);
    expect(find.byTooltip('Add Stock'), findsOneWidget);
    expect(find.byTooltip('Delete Stock'), findsOneWidget);
    await disposePage(tester);

    // The Pharmacist role holds adjustStock in the existing matrix,
    // so the same actions are offered; the service enforces the
    // permission on every call regardless of visibility.
    await pumpPage(tester, userId: 'user-pharmacist');
    expect(find.byTooltip('Edit Stock'), findsOneWidget);
    expect(find.byTooltip('Add Stock'), findsOneWidget);
    expect(find.byTooltip('Delete Stock'), findsOneWidget);
    await disposePage(tester);
  });

  testWidgets('Edit Stock sets the batch quantity and writes the ledger', (
    tester,
  ) async {
    await seedMedicine('med-1', 'Solo Med');
    await seedBatch('b1', 'med-1', 10);
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Edit Stock'));
    await settle(tester);
    expect(find.text('Stock Adjustment: Solo Med'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Actual Physical Quantity *'),
      '27',
    );
    await fillReason(tester, 'Stocktake count');
    await tester.tap(find.text('Save Correction'));
    await settle(tester);

    expect(find.text('Stock Adjustment: Solo Med'), findsNothing);
    expect(await batchQty('b1'), 27);
    final rows = await ledger();
    expect(rows, hasLength(1));
    expect(rows.single.batchId, 'b1');
    expect(rows.single.medicineId, 'med-1');
    expect(ScaledValueConverter.storageToQuantity(rows.single.quantity), 17);
    expect(rows.single.transactionType, InventoryTransactionType.adjustment);
    expect(rows.single.reason, 'Stocktake count');
    expect(rows.single.createdById, 'user-admin');
    // The row's stock pill reflects the new total immediately.
    expect(find.text('27'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('Add Stock increases the batch by the entered amount', (
    tester,
  ) async {
    await seedMedicine('med-1', 'Solo Med');
    await seedBatch('b1', 'med-1', 10);
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Add Stock'));
    await settle(tester);
    expect(find.text('Add Stock: Solo Med'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Quantity to Add *'),
      '5',
    );
    await fillReason(tester, 'Found stock');
    await tester.tap(find.text('Save Correction'));
    await settle(tester);

    expect(await batchQty('b1'), 15);
    final rows = await ledger();
    expect(rows, hasLength(1));
    expect(ScaledValueConverter.storageToQuantity(rows.single.quantity), 5);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('Delete Stock writes the batch off to zero, history kept', (
    tester,
  ) async {
    await seedMedicine('med-1', 'Solo Med');
    await seedBatch('b1', 'med-1', 10);
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Delete Stock'));
    await settle(tester);
    expect(find.text('Delete Stock: Solo Med'), findsOneWidget);
    // The write-off warning is part of the confirmation.
    expect(find.textContaining('writes off the batch'), findsOneWidget);

    await fillReason(tester, 'Water damage');
    // The dialog's destructive confirm button (the row's icon
    // button carries the same label as a tooltip, not as text).
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Delete Stock'),
      ),
    );
    await settle(tester);

    expect(await batchQty('b1'), 0);
    // The batch row itself is preserved — nothing is deleted.
    final batch = await (db.select(
      db.batches,
    )..where((t) => t.id.equals('b1'))).getSingleOrNull();
    expect(batch, isNotNull);
    expect(batch!.batchNumber, 'B-b1');
    final rows = await ledger();
    expect(rows, hasLength(1));
    expect(ScaledValueConverter.storageToQuantity(rows.single.quantity), -10);
    expect(rows.single.reason, 'Water damage');
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('multi-batch medicine: the picker targets the chosen batch', (
    tester,
  ) async {
    await seedMedicine('med-1', 'Multi Med');
    await seedBatch('b1', 'med-1', 5);
    await seedBatch('b2', 'med-1', 7);
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Edit Stock'));
    await settle(tester);
    expect(find.text('Select Batch'), findsOneWidget);
    expect(find.text('Batch No.: B-b1'), findsOneWidget);
    expect(find.text('Batch No.: B-b2'), findsOneWidget);

    await tester.tap(find.text('Batch No.: B-b2'));
    await settle(tester);
    expect(find.text('Stock Adjustment: Multi Med'), findsOneWidget);
    expect(find.text('Batch No.: B-b2'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Actual Physical Quantity *'),
      '20',
    );
    await fillReason(tester, 'Recount');
    await tester.tap(find.text('Save Correction'));
    await settle(tester);

    expect(await batchQty('b2'), 20);
    expect(await batchQty('b1'), 5);
    final rows = await ledger();
    expect(rows, hasLength(1));
    expect(rows.single.batchId, 'b2');
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('invalid operations are rejected without any DB change', (
    tester,
  ) async {
    await seedMedicine('med-1', 'Solo Med');
    await seedBatch('b1', 'med-1', 10);
    await pumpPage(tester);

    // Missing reason: the dialog stays open, nothing is written.
    await tester.tap(find.byTooltip('Edit Stock'));
    await settle(tester);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Actual Physical Quantity *'),
      '30',
    );
    await tester.tap(find.text('Save Correction'));
    await settle(tester);
    expect(find.text('Stock Adjustment: Solo Med'), findsOneWidget);
    expect(await batchQty('b1'), 10);
    expect(await ledger(), isEmpty);

    // Non-numeric quantity: same rejection path.
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Actual Physical Quantity *'),
      'abc',
    );
    await fillReason(tester, 'Recount');
    await tester.tap(find.text('Save Correction'));
    await settle(tester);
    expect(find.text('Enter a valid number'), findsWidgets);
    expect(find.text('Stock Adjustment: Solo Med'), findsOneWidget);
    expect(await batchQty('b1'), 10);
    expect(await ledger(), isEmpty);

    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(find.text('Stock Adjustment: Solo Med'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('batch-less medicine: Edit and Delete report no batches', (
    tester,
  ) async {
    await seedMedicine('med-none', 'No Batch Med');
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Edit Stock'));
    await settle(tester);
    expect(find.textContaining('no stock batches yet'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete Stock'));
    await settle(tester);
    expect(find.textContaining('no stock batches yet'), findsWidgets);
    expect(await ledger(), isEmpty);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('removal is rejected when no physical stock remains', (
    tester,
  ) async {
    await seedMedicine('med-zero', 'Zero Med');
    await seedBatch('bz', 'med-zero', 0);
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Delete Stock'));
    await settle(tester);
    expect(find.textContaining('no remaining stock to delete'), findsOneWidget);
    expect(await batchQty('bz'), 0);
    expect(await ledger(), isEmpty);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('editing a zero-quantity batch raises it from zero', (
    tester,
  ) async {
    await seedMedicine('med-zero', 'Zero Med');
    await seedBatch('bz', 'med-zero', 0);
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Edit Stock'));
    await settle(tester);
    expect(find.text('Stock Adjustment: Zero Med'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Actual Physical Quantity *'),
      '15',
    );
    await fillReason(tester, 'Stocktake found units');
    await tester.tap(find.text('Save Correction'));
    await settle(tester);

    expect(await batchQty('bz'), 15);
    final rows = await ledger();
    expect(rows, hasLength(1));
    expect(ScaledValueConverter.storageToQuantity(rows.single.quantity), 15);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('adding to a zero-quantity batch works from zero', (
    tester,
  ) async {
    await seedMedicine('med-zero', 'Zero Med');
    await seedBatch('bz', 'med-zero', 0);
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Add Stock'));
    await settle(tester);
    expect(find.text('Add Stock: Zero Med'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Quantity to Add *'),
      '8',
    );
    await fillReason(tester, 'Late delivery shelved');
    await tester.tap(find.text('Save Correction'));
    await settle(tester);

    expect(await batchQty('bz'), 8);
    final rows = await ledger();
    expect(rows, hasLength(1));
    expect(ScaledValueConverter.storageToQuantity(rows.single.quantity), 8);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  Future<void> fillFirstBatchForm(
    WidgetTester tester, {
    required String batchNumber,
    required String expiry,
    required String quantity,
    required String price,
  }) async {
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Batch No. *'),
      batchNumber,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Expiry Date *'),
      expiry,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Initial Quantity *'),
      quantity,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Purchase Price *'),
      price,
    );
  }

  Finder dialogAddStockButton() => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.text('Add Stock'),
  );

  testWidgets('first batch: Add Stock creates the batch end-to-end', (
    tester,
  ) async {
    await seedMedicine('med-none', 'No Batch Med');
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Add Stock'));
    await settle(tester);
    expect(find.text('Create First Batch: No Batch Med'), findsOneWidget);

    await fillFirstBatchForm(
      tester,
      batchNumber: 'FB-1',
      expiry: '2027-06-01',
      quantity: '12',
      price: '70',
    );
    await tester.tap(dialogAddStockButton());
    await settle(tester);

    expect(find.text('Create First Batch: No Batch Med'), findsNothing);
    final batches = await db.select(db.batches).get();
    expect(batches, hasLength(1));
    final batch = batches.single;
    expect(batch.medicineId, 'med-none');
    expect(batch.batchNumber, 'FB-1');
    expect(batch.expiryDate, '2027-06-01');
    expect(ScaledValueConverter.storageToQuantity(batch.currentQuantity), 12);
    expect(ScaledValueConverter.storageToQuantity(batch.receivedQuantity), 12);
    expect(ScaledValueConverter.storageToMoney(batch.purchasePrice), 70);
    final rows = await ledger();
    expect(rows, hasLength(1));
    expect(rows.single.batchId, batch.id);
    expect(rows.single.transactionType, InventoryTransactionType.adjustment);
    expect(ScaledValueConverter.storageToQuantity(rows.single.quantity), 12);
    expect(rows.single.reason, 'Initial stock (first batch)');
    expect(rows.single.createdById, 'user-admin');
    // The Medicines stock pill reflects the created stock.
    expect(find.text('12'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('first batch form rejects invalid input, creates nothing', (
    tester,
  ) async {
    await seedMedicine('med-none', 'No Batch Med');
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Add Stock'));
    await settle(tester);
    expect(find.text('Create First Batch: No Batch Med'), findsOneWidget);

    // Everything empty: every field complains, nothing is created.
    await tester.tap(dialogAddStockButton());
    await settle(tester);
    expect(find.text('Batch number is required'), findsOneWidget);
    expect(find.text('Enter a valid date (yyyy-MM-dd)'), findsOneWidget);
    expect(find.text('Enter a valid number'), findsWidgets);
    expect(await db.select(db.batches).get(), isEmpty);

    // Impossible date, zero quantity, negative price: still invalid.
    await fillFirstBatchForm(
      tester,
      batchNumber: 'FB-1',
      expiry: '2027-13-40',
      quantity: '0',
      price: '-5',
    );
    await tester.tap(dialogAddStockButton());
    await settle(tester);
    expect(find.text('Create First Batch: No Batch Med'), findsOneWidget);
    expect(await db.select(db.batches).get(), isEmpty);
    expect(await ledger(), isEmpty);

    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('cross-screen: Medicines-created stock shows in Inventory', (
    tester,
  ) async {
    await seedMedicine('med-none', 'No Batch Med');
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Add Stock'));
    await settle(tester);
    await fillFirstBatchForm(
      tester,
      batchNumber: 'FB-1',
      expiry: '2027-06-01',
      quantity: '12',
      price: '70',
    );
    await tester.tap(dialogAddStockButton());
    await settle(tester);
    expect(await db.select(db.batches).get(), hasLength(1));
    await disposePage(tester);

    // The same database behind the Inventory & Stock screen: the
    // medicine now lists there with the created total.
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    final user = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          authStateProvider.overrideWith(
            (ref) => FixedAuthNotifier(
              ref,
              AuthState(currentUser: user, currentPharmacy: pharmacy),
            ),
          ),
        ],
        child: const MaterialApp(
          locale: Locale('en'),
          supportedLocales: [Locale('en'), Locale('ar')],
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: InventoryPage(),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('No Batch Med'), findsWidgets);
    expect(find.textContaining('Total Stock: 12'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
