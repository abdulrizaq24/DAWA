import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/app/theme.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/medicines/medicines_page.dart';

/// C-5.3 Medicines & Categories redesign coverage: KPI values from
/// seeded data, the categories panel (counts + filtering), the
/// display-level status filter, the stock pill tones, pagination,
/// and the Admin-only pricing override visibility. Harness follows
/// the E4/C-5.1 pattern (seeded in-memory database, fixed signed-in
/// user).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-c53';
  const catA = 'cat-a';
  const catB = 'cat-b';

  late AppDatabase db;

  Future<void> seedMedicine(
    String id,
    String name, {
    String categoryId = catA,
    ControlledStatus status = ControlledStatus.otc,
    double reorderLevel = 0,
    bool isActive = true,
    bool isOverride = false,
  }) async {
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: drift.Value(categoryId),
            name: drift.Value(name),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(100)),
            reorderLevel: drift.Value(
              ScaledValueConverter.quantityToStorage(reorderLevel),
            ),
            prescriptionStatus: drift.Value(status),
            isActive: drift.Value(isActive),
            sellingPriceIsOverride: drift.Value(isOverride),
          ),
        );
  }

  Future<void> seedBatch(String id, String medicineId, double quantity) async {
    await db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: drift.Value(medicineId),
            batchNumber: drift.Value('B-$id'),
            expiryDate: const drift.Value('2027-06-01'),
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

  /// The shared catalog: 12 medicines (11 in Antibiotics, 1 in
  /// Analgesics), 2 non-OTC, 1 inactive, Med 02 manually priced.
  Future<void> seedCatalog() async {
    await seedMedicine(
      'med-01',
      'Med 01',
      status: ControlledStatus.prescription,
      reorderLevel: 10,
    );
    await seedMedicine(
      'med-02',
      'Med 02',
      status: ControlledStatus.controlled,
      isOverride: true,
    );
    await seedMedicine('med-03', 'Med 03', reorderLevel: 10);
    for (var i = 4; i <= 10; i++) {
      final n = i.toString().padLeft(2, '0');
      await seedMedicine('med-$n', 'Med $n');
    }
    await seedMedicine('med-inactive', 'Med Inactive', isActive: false);
    await seedMedicine('med-zebra', 'Zebra B', categoryId: catB);
    await seedBatch('batch-1', 'med-01', 5);
    await seedBatch('batch-3', 'med-03', 100);
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('C53 Pharmacy'),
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
            id: drift.Value(catA),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('Antibiotics'),
          ),
        );
    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value(catB),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('Analgesics'),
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

  Future<Override> authOverride(String userId) async {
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
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          await authOverride(userId),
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

  testWidgets('KPI cards show seeded totals', (tester) async {
    await seedCatalog();
    await pumpPage(tester);

    expect(find.text('Medicines & Categories'), findsOneWidget);
    expect(find.text('Total Medicines'), findsOneWidget);
    // '12' appears twice: the KPI value and the All Categories count.
    expect(find.text('12'), findsNWidgets(2));
    expect(find.text('Total Categories'), findsOneWidget);
    // The KPI label and Med 01's regulation badge share this text.
    expect(find.text('Prescription Required'), findsWidgets);
    // 2 of 12 medicines are non-OTC.
    expect(find.text('16.7% of total medicines'), findsOneWidget);
    expect(find.text('Low Stock Items'), findsOneWidget);
    // Low stock (usable <= reorder, active only): Med 01 (5 <= 10),
    // Med 02 and Med 04–10 and Zebra B (0 <= 0) = 10. Med 03 (100)
    // and the inactive medicine are excluded.
    expect(find.text('10'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('categories panel shows counts and filters the table', (
    tester,
  ) async {
    await seedCatalog();
    await pumpPage(tester);

    expect(find.text('All Categories'), findsOneWidget);
    expect(find.text('Antibiotics'), findsWidgets);
    // Per-category count from the full catalog.
    expect(find.text('11'), findsOneWidget);
    expect(find.text('Manage Categories'), findsWidgets);

    await tester.tap(find.text('Analgesics').first);
    await settle(tester);
    expect(find.text('Zebra B'), findsOneWidget);
    expect(find.text('Med 01'), findsNothing);
    expect(find.text('Showing 1–1 of 1 medicines'), findsOneWidget);

    await tester.tap(find.text('All Categories'));
    await settle(tester);
    expect(find.text('Med 01'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('status filter shows only inactive, then all again', (
    tester,
  ) async {
    await seedCatalog();
    await pumpPage(tester);

    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await settle(tester);
    await tester.tap(find.text('Inactive'));
    await settle(tester);

    expect(find.text('Med Inactive'), findsOneWidget);
    expect(find.text('Med 01'), findsNothing);
    expect(find.text('Showing 1–1 of 1 medicines'), findsOneWidget);

    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await settle(tester);
    await tester.tap(find.text('All Status'));
    await settle(tester);

    expect(find.text('Med 01'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('stock pill shows quantity with reorder-level tones', (
    tester,
  ) async {
    await seedCatalog();
    await pumpPage(tester);

    Color pillColor(String text) {
      final container = tester.widget<Container>(
        find
            .ancestor(of: find.text(text), matching: find.byType(Container))
            .first,
      );
      return (container.decoration as BoxDecoration).color!;
    }

    // Med 01: 5 remaining, reorder level 10 → warning tone.
    expect(find.text('5'), findsOneWidget);
    expect(pillColor('5'), AppColors.warningContainer);
    // Med 02: no stock → error tone. Several rows show a '0' pill;
    // the first in tree order is Med 02's (row order is by name).
    expect(find.text('0'), findsWidgets);
    expect(pillColor('0'), AppColors.errorContainer);
    // Med 03: 100 remaining, reorder level 10 → success tone.
    expect(find.text('100'), findsOneWidget);
    expect(pillColor('100'), AppColors.successContainer);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('pagination slices the table and updates the footer', (
    tester,
  ) async {
    await seedCatalog();
    await pumpPage(tester);

    expect(find.text('Showing 1–8 of 12 medicines'), findsOneWidget);
    // C-11 disclosure: rows are taller now (three more action
    // buttons per row flow the actions Wrap to two lines), so the
    // 8th row of the page slice can sit below the fold. The slice
    // itself is unchanged — scroll the row into view, then assert
    // its presence exactly as before.
    await tester.ensureVisible(find.text('Med 08', skipOffstage: false));
    await settle(tester);
    expect(find.text('Med 08'), findsOneWidget);
    expect(find.text('Med 09'), findsNothing);

    await tester.tap(find.byTooltip('Next page'));
    await settle(tester);

    expect(find.text('Showing 9–12 of 12 medicines'), findsOneWidget);
    expect(find.text('Med 09'), findsOneWidget);
    expect(find.text('Zebra B'), findsOneWidget);
    expect(find.text('Med 01'), findsNothing);

    await tester.tap(find.byTooltip('Previous page'));
    await settle(tester);

    expect(find.text('Showing 1–8 of 12 medicines'), findsOneWidget);
    expect(find.text('Med 01'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('override actions are Admin-only', (tester) async {
    await seedCatalog();
    await pumpPage(tester);

    // Admin: override on every row, resume only on the overridden
    // medicine (Med 02).
    expect(find.byTooltip('Override price'), findsWidgets);
    expect(find.byTooltip('Return to automatic pricing'), findsOneWidget);
    await disposePage(tester);

    // Pharmacist: no pricing actions, editing still offered (the
    // service layer enforces the rest, unchanged).
    await pumpPage(tester, userId: 'user-pharmacist');
    expect(find.byTooltip('Override price'), findsNothing);
    expect(find.byTooltip('Return to automatic pricing'), findsNothing);
    expect(find.byTooltip('Edit'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
