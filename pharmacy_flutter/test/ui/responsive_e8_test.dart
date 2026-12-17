import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/dashboard/dashboard_page.dart';
import 'package:pharmacy_flutter/ui/inventory/inventory_page.dart';
import 'package:pharmacy_flutter/ui/patients/patients_page.dart';
import 'package:pharmacy_flutter/ui/prescriptions/prescriptions_page.dart';
import 'package:pharmacy_flutter/ui/purchases/purchases_page.dart';
import 'package:pharmacy_flutter/ui/sales/sales_page.dart';

/// Phase E8 widget coverage — responsive UI (audit findings F-1,
/// F-3, F-5, F-11, F-12, F-13, F-14).
///
/// The core evidence is the viewport matrix: the real pages are
/// pumped at the 900x600 desktop minimum, two roomier sizes, and a
/// below-minimum 760x540 (the web build can be resized freely), in
/// English (LTR) and Arabic (RTL), including 130% text scaling.
/// Any RenderFlex overflow throws during layout and is caught by
/// the takeException() assertions — pre-E8, the POS alone overflowed
/// at 900x600 (22 px, grid cell), at 760x540, and in Arabic at both
/// 900x600 and 1280x720 (cart rows), and the payment dropdown's
/// intrinsic width overflowed the compact cart.
void main() {
  const pharmacyId = 'ph-e8';
  const categoryId = 'cat-e8';

  late AppDatabase db;
  late Pharmacy pharmacyRow;
  late User userRow;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('E8 Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
    pharmacyRow = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacyRow);
    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );
    // An admin signs in everywhere below: every page-level
    // permission gate passes, so the tests exercise layout, not
    // RBAC (which earlier phases cover).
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
    userRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();

    // Two stocked medicines (POS grid + inventory batches).
    for (final (id, name, form, price, qty, batch) in [
      ('med-1', 'Paracetamol 500mg', 'Tablet', 100, 10, 'B-111'),
      ('med-2', 'Amoxicillin 250mg', 'Capsule', 50, 5, 'B-222'),
    ]) {
      await db
          .into(db.medicines)
          .insert(
            MedicinesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              categoryId: const drift.Value(categoryId),
              name: drift.Value(name),
              dosageForm: drift.Value(form),
              baseUnit: const drift.Value('Strip'),
              sellingPrice: drift.Value(
                ScaledValueConverter.moneyToStorage(price),
              ),
              reorderLevel: drift.Value(
                ScaledValueConverter.quantityToStorage(1),
              ),
            ),
          );
      await db
          .into(db.batches)
          .insert(
            BatchesCompanion(
              id: drift.Value('batch-$id'),
              pharmacyId: const drift.Value(pharmacyId),
              medicineId: drift.Value(id),
              batchNumber: drift.Value(batch),
              expiryDate: drift.Value(
                PharmacyTime.expiryDatePlusDays(
                  PharmacyTime.todayExpiryString(),
                  365,
                ),
              ),
              purchasePrice: drift.Value(
                ScaledValueConverter.moneyToStorage(40),
              ),
              receivedQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(qty),
              ),
              currentQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(qty),
              ),
            ),
          );
    }

    // One patient, one pending prescription for that patient.
    await db
        .into(db.patients)
        .insert(
          const PatientsCompanion(
            id: drift.Value('pat-1'),
            pharmacyId: drift.Value(pharmacyId),
            patientNumber: drift.Value('P-001'),
            firstName: drift.Value('Ahmed'),
            lastName: drift.Value('Khalil'),
          ),
        );
    await db
        .into(db.prescriptions)
        .insert(
          PrescriptionsCompanion(
            id: const drift.Value('rx-1'),
            pharmacyId: const drift.Value(pharmacyId),
            patientId: const drift.Value('pat-1'),
            prescriptionNumber: const drift.Value('RX-001'),
            prescriberName: const drift.Value('Dr. Sara'),
            prescriptionDate: drift.Value(
              DateTime.now().millisecondsSinceEpoch,
            ),
            status: const drift.Value(PrescriptionStatus.pending),
          ),
        );
    await db
        .into(db.prescriptionItems)
        .insert(
          PrescriptionItemsCompanion(
            id: const drift.Value('rxi-1'),
            prescriptionId: const drift.Value('rx-1'),
            medicineId: const drift.Value('med-1'),
            quantityPrescribed: drift.Value(
              ScaledValueConverter.quantityToStorage(2),
            ),
          ),
        );

    // One ordered purchase order (receive-goods target).
    await db
        .into(db.suppliers)
        .insert(
          const SuppliersCompanion(
            id: drift.Value('sup-1'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('Nile Pharma'),
          ),
        );
    await db
        .into(db.purchases)
        .insert(
          const PurchasesCompanion(
            id: drift.Value('po-1'),
            pharmacyId: drift.Value(pharmacyId),
            supplierId: drift.Value('sup-1'),
            purchaseNumber: drift.Value('PO-001'),
            status: drift.Value(PurchaseStatus.ordered),
          ),
        );
    await db
        .into(db.purchaseItems)
        .insert(
          PurchaseItemsCompanion(
            id: const drift.Value('poi-1'),
            purchaseId: const drift.Value('po-1'),
            medicineId: const drift.Value('med-1'),
            orderedQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(10),
            ),
            unitCost: drift.Value(ScaledValueConverter.moneyToStorage(40)),
            totalCost: drift.Value(ScaledValueConverter.moneyToStorage(400)),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  List<Override> overrides() => [
    databaseProvider.overrideWithValue(db),
    authStateProvider.overrideWith(
      (ref) => FixedAuthNotifier(
        ref,
        AuthState(currentUser: userRow, currentPharmacy: pharmacyRow),
      ),
    ),
  ];

  Widget app({
    required Widget home,
    Locale locale = const Locale('en'),
    double? textScale,
  }) {
    return ProviderScope(
      overrides: overrides(),
      child: MaterialApp(
        locale: locale,
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: textScale == null
            ? null
            : (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!,
              ),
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

  Future<void> pumpAt(
    WidgetTester tester, {
    required Size size,
    required Widget home,
    Locale locale = const Locale('en'),
    double? textScale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      app(home: home, locale: locale, textScale: textScale),
    );
    await settle(tester);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  // ----------------------------------------------------------------
  // POS (F-1, F-12): the viewport matrix
  // ----------------------------------------------------------------

  for (final size in [
    const Size(900, 600),
    const Size(1024, 768),
    const Size(1280, 720),
    const Size(760, 540),
  ]) {
    testWidgets(
      'POS fits EN at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        await pumpAt(tester, size: size, home: const SalesPage());
        expect(tester.takeException(), isNull);

        // A usable grid cell and the checkout control, on-screen.
        final cell = find.text('Paracetamol 500mg');
        expect(cell, findsOneWidget);
        expect(tester.getRect(cell).width, greaterThan(60));
        final checkout = find.text('PAY NOW');
        expect(checkout, findsOneWidget);
        final rect = tester.getRect(checkout);
        expect(
          Rect.fromLTWH(0, 0, size.width, size.height).contains(rect.topLeft),
          isTrue,
        );
        expect(
          Rect.fromLTWH(
            0,
            0,
            size.width,
            size.height,
          ).contains(rect.bottomRight),
          isTrue,
        );
        await disposePage(tester);
      },
    );
  }

  for (final size in [const Size(900, 600), const Size(1280, 720)]) {
    testWidgets(
      'POS fits AR at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        await pumpAt(
          tester,
          size: size,
          locale: const Locale('ar'),
          home: const SalesPage(),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Paracetamol 500mg'), findsOneWidget);
        await disposePage(tester);
      },
    );
  }

  testWidgets('POS add-to-cart still works at 900x600 (EN)', (tester) async {
    await pumpAt(
      tester,
      size: const Size(900, 600),
      home: const SalesPage(),
    );
    await tester.tap(find.text('Paracetamol 500mg'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    // Grid cell + cart line both show the medicine name.
    expect(find.text('Paracetamol 500mg'), findsNWidgets(2));
    expect(find.text('PAY NOW'), findsOneWidget);
    await disposePage(tester);
  });

  testWidgets('POS fits at 900x600 with 130% text scale (EN + AR)', (
    tester,
  ) async {
    await pumpAt(
      tester,
      size: const Size(900, 600),
      textScale: 1.3,
      home: const SalesPage(),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Paracetamol 500mg'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await disposePage(tester);

    await pumpAt(
      tester,
      size: const Size(900, 600),
      locale: const Locale('ar'),
      textScale: 1.3,
      home: const SalesPage(),
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // ----------------------------------------------------------------
  // POS tooltips (F-11)
  // ----------------------------------------------------------------

  testWidgets('POS icon buttons carry EN tooltips', (tester) async {
    await pumpAt(
      tester,
      size: const Size(1280, 720),
      home: const SalesPage(),
    );
    // Search-clear appears once the search field has text.
    await tester.enterText(find.byType(TextField).first, 'parace');
    await settle(tester);
    expect(find.byTooltip('Clear'), findsOneWidget);

    await tester.tap(find.text('Paracetamol 500mg'));
    await settle(tester);
    expect(find.byTooltip('Increase quantity'), findsOneWidget);
    expect(find.byTooltip('Decrease quantity'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('POS icon buttons carry AR tooltips', (tester) async {
    await pumpAt(
      tester,
      size: const Size(1280, 720),
      locale: const Locale('ar'),
      home: const SalesPage(),
    );
    await tester.enterText(find.byType(TextField).first, 'parace');
    await settle(tester);
    expect(find.byTooltip('مسح'), findsOneWidget);

    await tester.tap(find.text('Paracetamol 500mg'));
    await settle(tester);
    expect(find.byTooltip('زيادة الكمية'), findsOneWidget);
    expect(find.byTooltip('تقليل الكمية'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // ----------------------------------------------------------------
  // Dashboard (F-3 convention + F-12 cells)
  // ----------------------------------------------------------------

  for (final size in [const Size(900, 600), const Size(760, 540)]) {
    testWidgets(
      'dashboard fits at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        await pumpAt(tester, size: size, home: const DashboardPage());
        expect(tester.takeException(), isNull);
        final viewport = Rect.fromLTWH(0, 0, size.width, size.height);
        // C-5.1: the dashboard KPI row is exactly the four pastel
        // cards of the redesign (the old Low Stock / Expired cards
        // moved into the bottom-row panels / Inventory).
        for (final title in [
          "Today's Sales",
          'Total Transactions',
          'Avg. Transaction',
          'Gross Margin',
        ]) {
          final finder = find.text(title);
          expect(finder, findsOneWidget, reason: title);
          final rect = tester.getRect(finder);
          expect(viewport.contains(rect.topLeft), isTrue, reason: title);
          expect(viewport.contains(rect.bottomRight), isTrue, reason: title);
        }
        await disposePage(tester);
      },
    );
  }

  // ----------------------------------------------------------------
  // Dialogs (F-5 scrollable bodies, F-14 clamped widths)
  // ----------------------------------------------------------------

  for (final (label, size, scale) in [
    ('760x540', const Size(760, 540), null),
    ('900x600 @1.3', const Size(900, 600), 1.3),
  ]) {
    testWidgets('prescription dialogs survive $label', (tester) async {
      await pumpAt(
        tester,
        size: size,
        textScale: scale,
        home: const PrescriptionsPage(),
      );
      expect(tester.takeException(), isNull);

      // Create dialog: scrollable body, actions reachable, form
      // validation still fires (the quantity field ships with a
      // default of 10 and the patient is pre-selected, so clear
      // the quantity to make the form invalid).
      await tester.tap(find.text('New Prescription'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      final save = find.text('Save Prescription');
      await tester.ensureVisible(save);
      await settle(tester);
      final qtyField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(qtyField.at(1), '');
      await tester.tap(save);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Close the create dialog, then open the create-PATIENT
      // dialog from the page header: it validates its name field.
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('New Patient'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      final patientSave = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ElevatedButton),
      );
      await tester.ensureVisible(patientSave);
      await tester.tap(patientSave);
      await settle(tester);
      expect(find.text('Required'), findsWidgets);
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    });

    testWidgets('dispense dialog survives $label', (tester) async {
      await pumpAt(
        tester,
        size: size,
        textScale: scale,
        home: const PrescriptionsPage(),
      );
      // C-5.6 disclosed change: the dispense row action is an icon
      // button now; it is located via its tooltip (same label text).
      final dispenseBtn = find.byTooltip('Dispensing');
      await tester.ensureVisible(dispenseBtn);
      await tester.tap(dispenseBtn);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      final confirm = find.text('Process Dispensing & Pay');
      await tester.ensureVisible(confirm);
      await settle(tester);
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    });

    testWidgets('inventory adjust dialog survives $label', (tester) async {
      await pumpAt(
        tester,
        size: size,
        textScale: scale,
        home: const InventoryPage(),
      );
      // Expand the medicine row, then open the batch adjust dialog.
      await tester.tap(find.text('Paracetamol 500mg'));
      await settle(tester);
      final adjust = find.byTooltip('Stock Adjustment');
      await tester.ensureVisible(adjust);
      await tester.tap(adjust);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      final submit = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ElevatedButton),
      );
      await tester.ensureVisible(submit);
      await settle(tester);
      // Empty submit: validation keeps the dialog open.
      await tester.tap(submit);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    });

    testWidgets('receive-goods dialog (700) survives $label', (tester) async {
      await pumpAt(
        tester,
        size: size,
        textScale: scale,
        home: const PurchasesPage(),
      );
      // C-5.5 disclosed change: the receive action is an icon
      // button now; locate it by its tooltip (same label text).
      final receive = find.byTooltip('Receive Goods');
      await tester.ensureVisible(receive);
      await tester.tap(receive);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      final submit = find.text('Save & Add to Stock');
      await tester.ensureVisible(submit);
      await settle(tester);
      // Empty batch number: the required-field validator fires.
      await tester.tap(submit);
      await settle(tester);
      expect(find.text('Required'), findsWidgets);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    });

    testWidgets('patient detail dialog (640) survives $label', (tester) async {
      await pumpAt(
        tester,
        size: size,
        textScale: scale,
        home: const PatientsPage(),
      );
      await tester.tap(find.textContaining('Ahmed'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      final close = find.text('Close');
      await tester.ensureVisible(close);
      await settle(tester);
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    });
  }

  // ----------------------------------------------------------------
  // Inventory search (F-13)
  // ----------------------------------------------------------------

  testWidgets('inventory batch search filters by medicine name', (
    tester,
  ) async {
    await pumpAt(
      tester,
      size: const Size(1280, 720),
      home: const InventoryPage(),
    );
    expect(find.text('Paracetamol 500mg'), findsOneWidget);
    expect(find.text('Amoxicillin 250mg'), findsOneWidget);

    // Everything the Paracetamol row displays (name + its
    // per-medicine stock figures) before filtering — filtering
    // must not change a visible row's contents, and clearing
    // must restore exactly this row.
    String rowText(String medicine) {
      final tile = find.ancestor(
        of: find.text(medicine),
        matching: find.byType(ExpansionTile),
      );
      return find
          .descendant(of: tile, matching: find.byType(Text))
          .evaluate()
          .map((e) => (e.widget as Text).data ?? '')
          .join('|');
    }

    final paracetamolRowBefore = rowText('Paracetamol 500mg');
    expect(paracetamolRowBefore, contains('10'));

    final field = find.byKey(const Key('inventoryBatchSearch'));
    await tester.enterText(field, 'amox');
    await settle(tester);
    expect(find.text('Amoxicillin 250mg'), findsOneWidget);
    expect(find.text('Paracetamol 500mg'), findsNothing);
    expect(tester.takeException(), isNull);

    // A query with no match shows the localized empty state.
    await tester.enterText(field, 'zzzz');
    await settle(tester);
    expect(find.text('No medicines found.'), findsOneWidget);

    // Clearing restores the full list, rows byte-identical.
    await tester.tap(
      find.descendant(of: field, matching: find.byTooltip('Clear')),
    );
    await settle(tester);
    expect(find.text('Paracetamol 500mg'), findsOneWidget);
    expect(find.text('Amoxicillin 250mg'), findsOneWidget);
    expect(rowText('Paracetamol 500mg'), paracetamolRowBefore);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}

/// An [AuthNotifier] pinned to a fixed signed-in state (same
/// pattern as the E4 harness).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}
