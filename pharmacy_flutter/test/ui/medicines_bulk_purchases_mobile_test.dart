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
import 'package:pharmacy_flutter/ui/bulk_entry/bulk_entry_page.dart';
import 'package:pharmacy_flutter/ui/medicines/medicines_page.dart';
import 'package:pharmacy_flutter/ui/purchases/purchases_page.dart';

/// Phone-width (360 dp, Galaxy A32 class) regression coverage for
/// Medicines, Bulk Entry and Purchases. The desktop-size widget
/// tests never built these layouts, so header/KPI/toolbar overflows
/// and the unlabelled receive icon shipped. Each page is pumped at
/// 360x800 with realistic seeded data, scrolled through in steps
/// (overflows only throw when built), and its dialogs are opened.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super.ref, AuthState fixedState) {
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

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> scrollThrough(
    WidgetTester tester, {
    int steps = 8,
    double fromY = 500,
  }) async {
    for (var i = 0; i < steps; i++) {
      await tester.dragFrom(Offset(180, fromY), const Offset(0, -320));
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        tester.takeException(),
        isNull,
        reason: 'exception while scrolling step $i',
      );
    }
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('Mobile Pharmacy'),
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
            name: drift.Value('Admin'),
            username: drift.Value('admin'),
            passwordHash: drift.Value('hash'),
          ),
        );
    adminRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();

    const categories = [
      ('cat-analgesics', 'Analgesics and Antipyretics'),
      ('cat-antibiotics', 'Antibiotics'),
      ('cat-vitamins', 'Vitamins and Supplements'),
    ];
    for (final (id, name) in categories) {
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              name: drift.Value(name),
            ),
          );
    }
    final medicines = <(String, String, String, ControlledStatus)>[
      (
        'med-panadol',
        'Panadol Extra Strength 500mg',
        'cat-analgesics',
        ControlledStatus.otc,
      ),
      (
        'med-amox',
        'Amoxicillin Trihydrate 250mg Capsules',
        'cat-antibiotics',
        ControlledStatus.prescription,
      ),
      (
        'med-tramadol',
        'Tramadol Hydrochloride 50mg',
        'cat-analgesics',
        ControlledStatus.controlled,
      ),
      for (var i = 4; i <= 10; i++)
        (
          'med-$i',
          'Medicine Number $i With A Long Name',
          'cat-vitamins',
          ControlledStatus.otc,
        ),
    ];
    for (final (id, name, categoryId, status) in medicines) {
      await db
          .into(db.medicines)
          .insert(
            MedicinesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              categoryId: drift.Value(categoryId),
              name: drift.Value(name),
              genericName: const drift.Value('Paracetamol'),
              dosageForm: const drift.Value('Tablet'),
              baseUnit: const drift.Value('Strip'),
              sellingPrice: drift.Value(
                ScaledValueConverter.moneyToStorage(150),
              ),
              reorderLevel: drift.Value(
                ScaledValueConverter.quantityToStorage(10),
              ),
              prescriptionStatus: drift.Value(status),
              sellingPriceIsOverride: drift.Value(id == 'med-amox'),
            ),
          );
      await db
          .into(db.batches)
          .insert(
            BatchesCompanion(
              id: drift.Value('batch-$id'),
              pharmacyId: const drift.Value(pharmacyId),
              medicineId: drift.Value(id),
              batchNumber: drift.Value('B-$id'),
              expiryDate: const drift.Value('2027-06-01'),
              purchasePrice: drift.Value(
                ScaledValueConverter.moneyToStorage(90),
              ),
              receivedQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(100),
              ),
              currentQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(100),
              ),
            ),
          );
    }

    await db
        .into(db.suppliers)
        .insert(
          const SuppliersCompanion(
            id: drift.Value('sup-1'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('Nile Pharmaceutical Distributors Ltd'),
            contactPerson: drift.Value('Ahmed'),
            phone: drift.Value('0123456789'),
          ),
        );
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final pos = <(String, String, PurchaseStatus)>[
      ('po-ordered', 'PO-2026-001', PurchaseStatus.ordered),
      ('po-partial', 'PO-2026-002', PurchaseStatus.partiallyReceived),
      ('po-received', 'PO-2026-003', PurchaseStatus.received),
      ('po-draft', 'PO-2026-004', PurchaseStatus.draft),
    ];
    for (final (id, number, status) in pos) {
      await db
          .into(db.purchases)
          .insert(
            PurchasesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              supplierId: const drift.Value('sup-1'),
              createdById: const drift.Value('user-admin'),
              purchaseNumber: drift.Value(number),
              status: drift.Value(status),
              purchaseDate: drift.Value(nowMs),
              totalAmount: drift.Value(
                ScaledValueConverter.moneyToStorage(9000),
              ),
            ),
          );
      await db
          .into(db.purchaseItems)
          .insert(
            PurchaseItemsCompanion(
              id: drift.Value('item-$id'),
              purchaseId: drift.Value(id),
              medicineId: const drift.Value('med-panadol'),
              orderedQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(100),
              ),
              unitCost: drift.Value(ScaledValueConverter.moneyToStorage(90)),
              totalCost: drift.Value(ScaledValueConverter.moneyToStorage(9000)),
            ),
          );
    }
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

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
    expect(tester.takeException(), isNull);
  }

  testWidgets('medicines page fits 360dp, scrolls, dialogs fit', (
    tester,
  ) async {
    await pumpPage(tester, const MedicinesPage());
    expect(find.text('Medicines & Categories'), findsOneWidget);
    expect(find.text('Total Medicines'), findsOneWidget);
    // Supporting line fully present (was clipped under the cards).
    expect(find.textContaining('of total medicines'), findsOneWidget);
    // Visibility rule: every header/category action labelled.
    expect(find.text('Bulk Entry'), findsOneWidget);
    expect(find.text('Add Medicine'), findsOneWidget);
    expect(find.text('Add Medicine Category'), findsOneWidget);
    expect(find.text('Manage Categories'), findsOneWidget);
    expect(find.textContaining('All Categories'), findsOneWidget);
    expect(find.textContaining('Antibiotics'), findsWidgets);

    // Override medicine's resume action labelled (first card).
    expect(
      find.widgetWithText(OutlinedButton, 'Return to automatic pricing'),
      findsWidgets,
    );
    await scrollThrough(tester);
    // Medicine cards built while scrolling through the panel.
    expect(find.textContaining('Showing'), findsWidgets);
    // Card actions are labelled, not icon-only.
    expect(find.widgetWithText(OutlinedButton, 'Edit'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Add Stock'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Override price'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Deactivate'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Edit Stock'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Delete Stock'), findsWidgets);
    // Pagination actions labelled, not bare chevrons.
    expect(find.text('Previous page'), findsOneWidget);
    expect(find.text('Next page'), findsOneWidget);
    expect(find.text('Items per page'), findsOneWidget);

    // Add Medicine dialog fits and scrolls at 360dp.
    await tester.ensureVisible(find.text('Add Medicine'));
    await settle(tester);
    await tester.tap(find.text('Add Medicine'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.dragFrom(const Offset(180, 500), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await settle(tester);

    // Manage Categories dialog fits.
    await tester.ensureVisible(find.text('Manage Categories'));
    await settle(tester);
    await tester.tap(find.text('Manage Categories'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    // Manage-dialog row actions labelled on phone.
    expect(find.widgetWithText(OutlinedButton, 'Edit'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Deactivate'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel').last);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('medicines page fits 412dp', (tester) async {
    await pumpPage(tester, const MedicinesPage(), size: const Size(412, 800));
    expect(find.text('Medicines & Categories'), findsOneWidget);
    await scrollThrough(tester, steps: 6);
    await disposePage(tester);
  });

  testWidgets('bulk entry fits 360dp on both tabs', (tester) async {
    await pumpPage(tester, const BulkEntryPage());
    expect(find.text('Categories'), findsWidgets);
    expect(find.text('100 / 200'), findsWidgets);
    expect(find.text('Master Data'), findsOneWidget);
    expect(find.text('Inventory Batches'), findsOneWidget);
    expect(find.text('Add row'), findsWidgets);
    expect(find.text('Validate'), findsOneWidget);
    expect(find.text('Confirm and Save'), findsOneWidget);

    // Build a category row so its grid renders, then scroll.
    await tester.tap(find.text('Add row').first);
    await settle(tester);
    expect(tester.takeException(), isNull);
    // Rows render as labelled cards with labelled row actions.
    expect(find.text('Category name'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Duplicate row'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Remove row'), findsWidgets);
    await scrollThrough(tester, steps: 6);

    // Batches tab + a batch row.
    await tester.tap(find.widgetWithText(Tab, 'Inventory Batches'));
    await settle(tester);
    await tester.tap(find.text('Add row').first);
    await settle(tester);
    expect(tester.takeException(), isNull);
    // Batch card fields + labelled expiry picker visible.
    expect(find.text('Batch No.'), findsWidgets);
    expect(find.widgetWithText(TextButton, 'Pick expiry date'), findsWidgets);
    await scrollThrough(tester, steps: 4);

    // Validate shows the preview panel without overflow.
    await tester.tap(find.text('Validate'));
    await settle(tester);
    expect(find.text('Preview'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('purchases page fits 360dp with labelled Receive button', (
    tester,
  ) async {
    await pumpPage(tester, const PurchasesPage());
    expect(find.text('PO-2026-001'), findsOneWidget);
    // Ordered items are visible on the card.
    expect(find.textContaining('Panadol'), findsWidgets);
    expect(find.textContaining('Ordered Qty'), findsWidgets);
    // Receive is a labelled button, not a bare icon.
    final receive = find.widgetWithText(ElevatedButton, 'Receive Goods');
    expect(receive, findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Cancel'), findsWidgets);
    expect(find.text('Distributor'), findsOneWidget);
    expect(find.text('Create Purchase Order'), findsOneWidget);
    expect(find.text('Ordered'), findsWidgets);
    expect(tester.takeException(), isNull);

    // Receive dialog opens from the labelled button and fits.
    await tester.ensureVisible(receive.first);
    await settle(tester);
    await tester.tap(receive.first);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.textContaining('Goods Receipt for PO:'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.dragFrom(const Offset(180, 500), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel').last);
    await settle(tester);

    await scrollThrough(tester, steps: 6);

    // Create PO dialog fits.
    await tester.ensureVisible(find.text('Create Purchase Order'));
    await settle(tester);
    await tester.tap(find.text('Create Purchase Order'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel').last);
    await settle(tester);

    // Manage distributors dialog fits.
    await tester.ensureVisible(find.text('Distributor'));
    await settle(tester);
    await tester.tap(find.text('Distributor'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    // Manage-dialog row actions labelled on phone.
    expect(find.widgetWithText(OutlinedButton, 'Edit'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Deactivate'), findsWidgets);
    expect(find.text('Add Supplier / Distributor'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel').last);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
