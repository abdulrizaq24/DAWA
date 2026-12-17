import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/bulk_entry/bulk_entry_page.dart';

/// Feature A — Bulk Entry bulk-add (100/200 rows) and empty-row
/// skipping.
///
/// The bulk-add selector on each grid card appends 100 or 200
/// empty rows in one action without touching existing row state.
/// Fully-empty rows are excluded from the validate/commit
/// pipeline at the page level and are accounted for as skipped in
/// the preview and the results dialog; partially-filled rows go
/// through the existing validation unchanged.
///
/// Harness mirrors test/ui/bulk_entry_test.dart. TextField order
/// inside a grid card follows the grid columns: Medicines 11 per
/// row, Batches 5 per row, Categories 1 per row.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super.ref, AuthState initial) {
    state = initial;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  late AppDatabase db;
  late Pharmacy pharmacy;
  late User admin;
  late String seededCategoryId;
  late String seededMedicineId;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final pharmacyId = UuidGenerator.v4();
    pharmacy = await db
        .into(db.pharmacies)
        .insertReturning(
          PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: const drift.Value('Test Pharmacy'),
          ),
        );
    PharmacyRuntimeConfig.apply(pharmacy);
    final adminRole = await db
        .into(db.roles)
        .insertReturning(
          RolesCompanion(
            id: drift.Value(UuidGenerator.v4()),
            name: const drift.Value(RoleName.admin),
          ),
        );
    admin = await db
        .into(db.users)
        .insertReturning(
          UsersCompanion(
            id: drift.Value(UuidGenerator.v4()),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value(adminRole.id),
            name: const drift.Value('Admin'),
            username: const drift.Value('admin'),
            passwordHash: const drift.Value('hash'),
          ),
        );
    seededCategoryId = UuidGenerator.v4();
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion(
            id: drift.Value(seededCategoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('Seeded'),
          ),
        );
    seededMedicineId = UuidGenerator.v4();
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(seededMedicineId),
            pharmacyId: drift.Value(pharmacyId),
            categoryId: drift.Value(seededCategoryId),
            name: const drift.Value('SeededMed'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('tablet'),
            sellingPrice: const drift.Value(1000),
            barcode: const drift.Value('777888'),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.textScaleFactorTestValue = 0.85;
    addTearDown(
      () => tester.platformDispatcher.clearTextScaleFactorTestValue(),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          authStateProvider.overrideWith(
            (ref) => FixedAuthNotifier(
              ref,
              AuthState(currentUser: admin, currentPharmacy: pharmacy),
            ),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: const BulkEntryPage(),
        ),
      ),
    );
    await settle(tester);
  }

  Finder sectionCard(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(Card));

  Finder sectionFields(String title) =>
      find.descendant(of: sectionCard(title), matching: find.byType(TextField));

  String fieldText(WidgetTester tester, Finder field) =>
      tester.widget<TextField>(field).controller?.text ?? '';

  Future<void> openBatchesTab(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(Tab, 'Inventory Batches'));
    await settle(tester);
  }

  /// Opens the bulk-add selector on a grid card and chooses the
  /// [count] menu entry ('100' or '200'). The menu item is matched
  /// by widget value, not by text: the grids' row-number gutters
  /// render the same numerals as text.
  Future<void> bulkAdd(WidgetTester tester, String key, String count) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is PopupMenuItem<int> && w.value.toString() == count,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
  }

  /// The skipped-empty-rows label: the localization key
  /// 'bulkEmptyRowsSkipped' is pending addition by the
  /// localization owner; until then AppLocalizations falls back
  /// to the key itself. Accept either rendering.
  Finder skippedLabel() => find.byWidgetPredicate(
    (w) =>
        w is Text &&
        (w.data == 'bulkEmptyRowsSkipped' || w.data == 'Empty rows skipped'),
  );

  testWidgets('bulk-add 100 appends exactly 100 rows to the '
      'categories, medicines and batches grids', (tester) async {
    await pumpPage(tester);

    // Medicines start with one row (11 text fields).
    expect(sectionFields('Medicines'), findsNWidgets(11));
    await bulkAdd(tester, 'bulk-add-many-medicines', '100');
    expect(sectionFields('Medicines'), findsNWidgets(11 * 101));

    // Categories start empty.
    expect(sectionFields('Categories'), findsNothing);
    await bulkAdd(tester, 'bulk-add-many-categories', '100');
    expect(sectionFields('Categories'), findsNWidgets(100));

    // Batches start empty (5 text fields per row).
    await openBatchesTab(tester);
    expect(sectionFields('Inventory Batches'), findsNothing);
    await bulkAdd(tester, 'bulk-add-many-batches', '100');
    expect(sectionFields('Inventory Batches'), findsNWidgets(5 * 100));
    await unmountAndFlush(tester);
  });

  testWidgets('bulk-add 200 appends exactly 200 rows; the '
      '200-row batch grid (1000 controllers) stays editable', (tester) async {
    await pumpPage(tester);

    await openBatchesTab(tester);
    final watch = Stopwatch()..start();
    await bulkAdd(tester, 'bulk-add-many-batches', '200');
    watch.stop();
    debugPrint(
      'bulk-add 200 batch rows: menu + build took '
      '${watch.elapsedMilliseconds} ms',
    );
    expect(sectionFields('Inventory Batches'), findsNWidgets(5 * 200));

    // The grid stays usable: the first row accepts input.
    await tester.enterText(
      sectionFields('Inventory Batches').first,
      'SeededMed',
    );
    await tester.pump();
    expect(
      fieldText(tester, sectionFields('Inventory Batches').first),
      'SeededMed',
    );
    await unmountAndFlush(tester);
  });

  testWidgets('existing rows keep their entered text across a '
      'bulk append on every grid', (tester) async {
    await pumpPage(tester);

    // Medicines first: once a grid card grows by 100 rows, the
    // cards below it fall outside the page ListView's build range
    // until scrolled to, so each grid is exercised while it is
    // still near the top.
    final medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(0), 'Cetirizine');
    await tester.enterText(medFields.at(1), 'Seeded');
    await bulkAdd(tester, 'bulk-add-many-medicines', '100');
    expect(fieldText(tester, sectionFields('Medicines').at(0)), 'Cetirizine');
    expect(fieldText(tester, sectionFields('Medicines').at(1)), 'Seeded');

    // Categories: one typed row, then bulk-append.
    await tester.tap(
      find.descendant(
        of: sectionCard('Categories'),
        matching: find.text('Add row'),
      ),
    );
    await settle(tester);
    await tester.enterText(sectionFields('Categories').first, 'Analgesics');
    await bulkAdd(tester, 'bulk-add-many-categories', '100');
    expect(sectionFields('Categories'), findsNWidgets(101));
    expect(fieldText(tester, sectionFields('Categories').first), 'Analgesics');

    // Batches: one typed row, then bulk-append.
    await openBatchesTab(tester);
    await tester.tap(
      find.descendant(
        of: sectionCard('Inventory Batches'),
        matching: find.text('Add row'),
      ),
    );
    await settle(tester);
    await tester.enterText(
      sectionFields('Inventory Batches').at(0),
      'SeededMed',
    );
    await tester.enterText(sectionFields('Inventory Batches').at(1), 'B-KEEP');
    await bulkAdd(tester, 'bulk-add-many-batches', '100');
    expect(
      fieldText(tester, sectionFields('Inventory Batches').at(0)),
      'SeededMed',
    );
    expect(
      fieldText(tester, sectionFields('Inventory Batches').at(1)),
      'B-KEEP',
    );
    await unmountAndFlush(tester);
  });

  testWidgets('validate + commit: valid rows are saved, the '
      'invalid partial row is reported, and the 200 empty rows '
      'are counted as skipped and write nothing', (tester) async {
    await pumpPage(tester);

    // Medicine row 1 (the initial row): valid.
    var medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(0), 'Cetirizine');
    await tester.enterText(medFields.at(1), 'Seeded');
    await tester.enterText(medFields.at(6), 'Tablet');
    await tester.enterText(medFields.at(7), 'tablet');

    // Medicine row 2: partially filled (form + unit, no name) —
    // must go through validation and be reported invalid, never
    // silently discarded.
    await tester.tap(
      find.descendant(
        of: sectionCard('Medicines'),
        matching: find.text('Add row'),
      ),
    );
    await settle(tester);
    medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(17), 'Tablet');
    await tester.enterText(medFields.at(18), 'tablet');

    // 100 fully-empty medicine rows.
    await bulkAdd(tester, 'bulk-add-many-medicines', '100');
    expect(sectionFields('Medicines'), findsNWidgets(11 * 102));

    // Batch row 1: valid, for the seeded medicine. Then 100
    // fully-empty batch rows.
    await openBatchesTab(tester);
    await tester.tap(
      find.descendant(
        of: sectionCard('Inventory Batches'),
        matching: find.text('Add row'),
      ),
    );
    await settle(tester);
    final batchFields = sectionFields('Inventory Batches');
    await tester.enterText(batchFields.at(0), 'SeededMed');
    await tester.enterText(batchFields.at(1), 'B-A1');
    await tester.enterText(batchFields.at(2), '10');
    await tester.enterText(batchFields.at(3), '100.00');
    await tester.enterText(batchFields.at(4), '2027-01-31');
    await bulkAdd(tester, 'bulk-add-many-batches', '100');
    expect(sectionFields('Inventory Batches'), findsNWidgets(5 * 101));

    await tester.tap(find.text('Validate'));
    await settle(tester);

    // Preview: only the two non-empty medicine rows and the one
    // batch row are in the pipeline; the 200 empty rows are
    // accounted for as skipped.
    expect(find.text('Preview'), findsOneWidget);
    expect(skippedLabel(), findsWidgets);
    expect(find.text('200'), findsWidgets);

    await tester.tap(find.text('Confirm and Save'));
    await settle(tester);

    // Results: 1 medicine + 1 batch created, the partial row
    // rejected under its GRID row number (row 2), 200 empties
    // skipped.
    expect(find.text('Bulk Entry Result'), findsOneWidget);
    expect(find.text('Medicines created'), findsOneWidget);
    expect(find.text('Batches created'), findsOneWidget);
    expect(find.text('Rejected rows'), findsOneWidget);
    expect(find.textContaining('Medicine row 2'), findsOneWidget);
    expect(skippedLabel(), findsWidgets);
    await tester.tap(find.text('Close'));
    await settle(tester);

    // Database: exactly the valid rows were written — nothing
    // for the partial row, nothing for any empty row.
    final meds = await db.select(db.medicines).get();
    expect(meds, hasLength(2)); // SeededMed + Cetirizine
    expect(meds.where((m) => m.name == 'Cetirizine'), hasLength(1));
    final batches = await db.select(db.batches).get();
    expect(batches, hasLength(1));
    expect(batches.single.batchNumber, 'B-A1');
    expect(batches.single.medicineId, seededMedicineId);
    final cats = await db.select(db.categories).get();
    expect(cats, hasLength(1)); // only the seeded category
    await unmountAndFlush(tester);
  });
}

/// Unmounts the page inside the test body and elapses fake time so
/// pending timers fire before the binding's end-of-test check.
Future<void> unmountAndFlush(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 25; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 30)),
  );
  await tester.pump();
}
