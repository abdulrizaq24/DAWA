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
import 'package:pharmacy_flutter/ui/inventory/inventory_page.dart';
import 'package:pharmacy_flutter/ui/patients/patients_page.dart';
import 'package:pharmacy_flutter/ui/prescriptions/prescriptions_page.dart';
import 'package:pharmacy_flutter/ui/sales/sales_page.dart';

/// Phone-width (360dp, Galaxy A32 class) audit for prescriptions,
/// patients, POS and inventory. Desktop-sized pumps let the
/// prescriptions table overflow a real phone by 48px; these tests
/// pump at phone width with realistic seeded data, scroll every
/// surface, and assert no layout exception throughout.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-mobile';

  late AppDatabase db;
  late Pharmacy pharmacyRow;
  late User adminRow;

  String plusDays(int days) =>
      PharmacyTime.expiryDatePlusDays(PharmacyTime.todayExpiryString(), days);

  Future<void> seedMedicine(
    String id,
    String name, {
    String form = 'Tablet',
    double reorder = 5,
  }) => db
      .into(db.medicines)
      .insert(
        MedicinesCompanion(
          id: drift.Value(id),
          pharmacyId: const drift.Value(pharmacyId),
          categoryId: const drift.Value('cat-mobile'),
          name: drift.Value(name),
          dosageForm: drift.Value(form),
          baseUnit: const drift.Value('Strip'),
          sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(250)),
          reorderLevel: drift.Value(
            ScaledValueConverter.quantityToStorage(reorder),
          ),
        ),
      );

  Future<void> seedBatch(
    String id,
    String medicineId,
    String batchNumber,
    int expiryInDays,
    double qty,
  ) => db
      .into(db.batches)
      .insert(
        BatchesCompanion(
          id: drift.Value(id),
          pharmacyId: const drift.Value(pharmacyId),
          medicineId: drift.Value(medicineId),
          batchNumber: drift.Value(batchNumber),
          expiryDate: drift.Value(plusDays(expiryInDays)),
          purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(120)),
          receivedQuantity: drift.Value(
            ScaledValueConverter.quantityToStorage(qty),
          ),
          currentQuantity: drift.Value(
            ScaledValueConverter.quantityToStorage(qty),
          ),
        ),
      );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('DAWA Mobile Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
    pharmacyRow = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacyRow);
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
            name: drift.Value('Abdulrizaq Administrator'),
            username: drift.Value('admin'),
            passwordHash: drift.Value('hash'),
          ),
        );
    adminRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();
    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value('cat-mobile'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );

    // Catalog: in-stock, out-of-stock (the user's panadol case),
    // expiring-soon, expired and low-stock medicines.
    await seedMedicine('med-para', 'Paracetamol 500mg Extra Strength');
    await seedBatch('b-para-1', 'med-para', 'BATCH-PARA-2026-001', 365, 40);
    await seedBatch('b-para-2', 'med-para', 'BATCH-PARA-2026-002', 30, 6);
    await seedMedicine('med-panadol', 'Panadol Advance 500mg');
    await seedBatch('b-panadol', 'med-panadol', 'BATCH-PAN-001', 365, 0);
    await seedMedicine('med-amox', 'Amoxicillin Trihydrate 500mg Capsules');
    await seedBatch('b-amox-exp', 'med-amox', 'BATCH-AMOX-OLD', -10, 7);
    await seedBatch('b-amox-ok', 'med-amox', 'BATCH-AMOX-NEW', 200, 3);
    await seedMedicine(
      'med-syrup',
      'Children Cough Syrup 100ml',
      form: 'Syrup',
    );
    await seedBatch('b-syrup', 'med-syrup', 'BATCH-SYR-001', 45, 2);

    // Patients: long names/phones, one inactive.
    final patients = <(String, String, String, String, bool)>[
      ('pat-1', 'P-0001', 'Amina Hassan Mohamed', '+249 912 345 678', true),
      ('pat-2', 'P-0002', 'Budi Santoso Wijaya', '+62 812 3456 7890', true),
      ('pat-3', 'P-0003', 'Fatima Al-Zahra', '+249 900 111 222', false),
      ('pat-4', 'P-0004', 'Yusuf Ibrahim Khalil', '+249 955 444 333', true),
    ];
    for (final (id, number, name, phone, active) in patients) {
      await db
          .into(db.patients)
          .insert(
            PatientsCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              patientNumber: drift.Value(number),
              firstName: drift.Value(name),
              phone: drift.Value(phone),
              isActive: drift.Value(active),
            ),
          );
    }

    // Prescriptions in every status, long prescriber names.
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final rxs = <(String, String, PrescriptionStatus, String, String)>[
      (
        'rx-1',
        'RX-2026-0001',
        PrescriptionStatus.pending,
        'pat-1',
        'dr. Ahmed Fathi Suliman Elfaki',
      ),
      (
        'rx-2',
        'RX-2026-0002',
        PrescriptionStatus.partiallyDispensed,
        'pat-2',
        'dr. Sarah Kioko Wanjiru',
      ),
      (
        'rx-3',
        'RX-2026-0003',
        PrescriptionStatus.dispensed,
        'pat-4',
        'dr. Amin',
      ),
      (
        'rx-4',
        'RX-2026-0004',
        PrescriptionStatus.cancelled,
        'pat-1',
        'dr. Kioko',
      ),
      (
        'rx-5',
        'RX-2026-0005',
        PrescriptionStatus.pending,
        'pat-4',
        'dr. Mohamed Elamin Abdelrahman',
      ),
    ];
    for (final (id, number, status, patientId, doctor) in rxs) {
      await db
          .into(db.prescriptions)
          .insert(
            PrescriptionsCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              patientId: drift.Value(patientId),
              createdById: const drift.Value('user-admin'),
              prescriptionNumber: drift.Value(number),
              prescriberName: drift.Value(doctor),
              prescriptionDate: drift.Value(nowMs),
              status: drift.Value(status),
            ),
          );
      await db
          .into(db.prescriptionItems)
          .insert(
            PrescriptionItemsCompanion(
              id: drift.Value('item-$id'),
              prescriptionId: drift.Value(id),
              medicineId: const drift.Value('med-para'),
              quantityPrescribed: drift.Value(
                ScaledValueConverter.quantityToStorage(10),
              ),
              quantityDispensed: drift.Value(
                ScaledValueConverter.quantityToStorage(
                  status == PrescriptionStatus.partiallyDispensed ? 4 : 0,
                ),
              ),
              directions: const drift.Value('3x1 after meals'),
            ),
          );
    }

    // One audit-trail transaction for the inventory audit tab.
    await db
        .into(db.inventoryTransactions)
        .insert(
          InventoryTransactionsCompanion(
            id: const drift.Value('tx-1'),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: const drift.Value('med-para'),
            batchId: const drift.Value('b-para-1'),
            createdById: const drift.Value('user-admin'),
            transactionType: const drift.Value(
              InventoryTransactionType.adjustment,
            ),
            quantity: drift.Value(ScaledValueConverter.quantityToStorage(5)),
            referenceType: const drift.Value(ReferenceType.adjustment),
            reason: const drift.Value('Cycle count correction'),
            createdAt: drift.Value(nowMs),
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
    WidgetTester tester,
    Widget page, {
    Size size = const Size(360, 800),
  }) async {
    tester.view.physicalSize = size;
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
              AuthState(currentUser: adminRow, currentPharmacy: pharmacyRow),
            ),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: page,
        ),
      ),
    );
    await settle(tester);
    expect(tester.takeException(), isNull, reason: 'initial pump overflow');
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  /// Drag [finder] upward in steps, asserting no layout exception
  /// at every step (rows built lazily while scrolling are where
  /// phone overflows hide).
  Future<void> scrollThrough(
    WidgetTester tester,
    Finder finder, {
    int steps = 6,
  }) async {
    for (var i = 0; i < steps; i++) {
      if (finder.evaluate().isEmpty) break;
      await tester.drag(finder.first, const Offset(0, -220));
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        tester.takeException(),
        isNull,
        reason: 'overflow while scrolling (step $i)',
      );
    }
    await settle(tester);
    expect(tester.takeException(), isNull);
  }

  void expectWithinPhone(WidgetTester tester, Finder finder, double width) {
    for (final element in finder.evaluate()) {
      final rect = tester.getRect(find.byWidget(element.widget));
      expect(rect.left, greaterThanOrEqualTo(0), reason: '$rect off left');
      expect(
        rect.right,
        lessThanOrEqualTo(width),
        reason: '$rect off right edge of ${width}dp phone',
      );
    }
  }

  testWidgets('prescriptions 360dp: cards, actions fully on-screen', (
    tester,
  ) async {
    await pumpPage(tester, const PrescriptionsPage());

    expect(find.text('RX-2026-0001'), findsOneWidget);
    expect(find.text('Pending'), findsWidgets);
    // Dispense + cancel on pending/partial rows, fully inside the
    // 360dp width with >=40dp tap targets.
    final dispense = find.byTooltip('Dispensing');
    final cancel = find.byTooltip('Cancel Prescription');
    expect(dispense, findsWidgets);
    expect(cancel, findsWidgets);
    expectWithinPhone(tester, dispense, 360);
    expectWithinPhone(tester, cancel, 360);
    for (final finder in [dispense.first, cancel.first]) {
      final size = tester.getSize(finder);
      expect(size.width, greaterThanOrEqualTo(40));
      expect(size.height, greaterThanOrEqualTo(40));
    }

    await scrollThrough(tester, find.byType(ListView));
    expect(find.text('RX-2026-0005'), findsOneWidget);
    expectWithinPhone(tester, find.byTooltip('Cancel Prescription'), 360);

    // Cancel action is actually tappable: it opens its dialog.
    await tester.ensureVisible(find.byTooltip('Cancel Prescription').first);
    await settle(tester);
    await tester.tap(find.byTooltip('Cancel Prescription').first);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('prescriptions 412dp sanity', (tester) async {
    await pumpPage(
      tester,
      const PrescriptionsPage(),
      size: const Size(412, 915),
    );
    expect(find.text('RX-2026-0001'), findsOneWidget);
    expectWithinPhone(tester, find.byTooltip('Cancel Prescription'), 412);
    await scrollThrough(tester, find.byType(ListView));
    await disposePage(tester);
  });

  testWidgets('patients 360dp: rows, actions and dialogs fit', (tester) async {
    await pumpPage(tester, const PatientsPage());

    expect(find.textContaining('Amina Hassan'), findsOneWidget);
    // Every action labeled and on-screen (nothing icon-only,
    // nothing behind horizontal scroll).
    for (final label in ['Patient Details', 'Edit Patient', 'Deactivate']) {
      expect(find.text(label), findsWidgets, reason: '$label visible');
      expectWithinPhone(tester, find.text(label), 360);
    }
    expect(find.text('Items per page'), findsOneWidget);
    expectWithinPhone(tester, find.text('Items per page'), 360);
    await scrollThrough(tester, find.byType(ListView));

    // Details dialog fits and scrolls.
    await tester.ensureVisible(find.text('Patient Details').first);
    await settle(tester);
    await tester.tap(find.text('Patient Details').first);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsOneWidget);
    await scrollThrough(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(SingleChildScrollView),
      ),
      steps: 3,
    );
    await tester.tap(find.text('Close'));
    await settle(tester);

    // New-patient form dialog fits.
    await tester.tap(find.text('New Patient').first);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('POS 360dp: catalog, add to cart, cart sheet checkout', (
    tester,
  ) async {
    await pumpPage(tester, const SalesPage());

    expect(find.textContaining('Paracetamol'), findsOneWidget);
    expect(find.text('Out of Stock'), findsOneWidget);
    // All dosage-form filter chips visible without horizontal
    // scroll, and the add-to-cart affordance is labeled.
    for (final chip in ['All Products', 'Tablet', 'Syrup']) {
      expect(find.text(chip), findsWidgets, reason: '$chip chip visible');
      expectWithinPhone(tester, find.text(chip), 360);
    }
    expect(find.text('Cart'), findsWidgets);
    await scrollThrough(tester, find.byType(GridView), steps: 3);
    // Back to the top of the catalog.
    for (var i = 0; i < 3; i++) {
      await tester.drag(find.byType(GridView).first, const Offset(0, 300));
      await tester.pump(const Duration(milliseconds: 150));
    }
    await settle(tester);
    expect(tester.takeException(), isNull);

    // Out-of-stock medicine explains the refusal instead of
    // silently ignoring the tap, and adds nothing.
    await tester.ensureVisible(find.textContaining('Panadol').first);
    await settle(tester);
    await tester.tap(find.textContaining('Panadol').first);
    await settle(tester);
    expect(find.text('Medicine is out of stock or expired!'), findsOneWidget);
    expect(find.textContaining('Cart (0)'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);

    // In-stock medicine adds to the cart.
    await tester.ensureVisible(find.textContaining('Paracetamol').first);
    await settle(tester);
    await tester.tap(find.textContaining('Paracetamol').first);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Cart (1)'), findsOneWidget);

    // Open the cart sheet: line item, steppers, payment, checkout.
    await tester.tap(find.textContaining('Cart (1)'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Increase quantity'), findsOneWidget);
    await tester.tap(find.byTooltip('Increase quantity'));
    await settle(tester);
    expect(tester.takeException(), isNull);

    expect(find.text('Clear'), findsOneWidget);
    final payNow = find.textContaining('PAY NOW');
    await tester.ensureVisible(payNow);
    await settle(tester);
    expect(payNow, findsOneWidget);
    expectWithinPhone(tester, payNow, 360);
    expect(tester.takeException(), isNull);

    // Checkout opens the PIN dialog with labeled actions, all
    // on-screen at 360dp.
    await tester.tap(payNow);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Sales PIN Authorization'), findsOneWidget);
    expect(find.text('Authorize'), findsOneWidget);
    expectWithinPhone(tester, find.text('Authorize'), 360);
    expectWithinPhone(tester, find.text('Cancel'), 360);
    await tester.tap(find.text('Cancel').last);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('inventory 360dp: all tabs scroll without overflow', (
    tester,
  ) async {
    await pumpPage(tester, const InventoryPage());

    // All five tab labels visible at once (no scrollable tab bar
    // hiding the last tabs off-screen).
    for (final tab in [
      'Batches & Stock List',
      'Expiring Soon (<60 days)',
      'Expired Batches',
      'Low Stock',
      'Stock Mutation Audit Trail',
    ]) {
      expect(find.text(tab), findsOneWidget, reason: '$tab visible');
      expectWithinPhone(tester, find.text(tab), 360);
    }
    expect(find.textContaining('Amoxicillin'), findsWidgets);
    // Expand a medicine to reveal its batch rows + actions.
    await tester.tap(find.textContaining('Amoxicillin').first);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Stock Adjustment'), findsWidgets);
    expectWithinPhone(tester, find.text('Stock Adjustment'), 360);
    expect(find.text('Edit Expiry Date'), findsWidgets);
    expectWithinPhone(tester, find.text('Edit Expiry Date'), 360);
    await scrollThrough(tester, find.byType(ListView));

    for (final tab in [
      'Expiring Soon (<60 days)',
      'Expired Batches',
      'Low Stock',
      'Stock Mutation Audit Trail',
    ]) {
      final tabFinder = find.text(tab);
      expectWithinPhone(tester, tabFinder, 360);
      await tester.tap(tabFinder);
      await settle(tester);
      expect(tester.takeException(), isNull, reason: 'tab $tab overflow');
      await scrollThrough(tester, find.byType(ListView), steps: 3);
    }
    await disposePage(tester);
  });
}
