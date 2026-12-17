import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

/// Native Combined Bulk Entry UI — spreadsheet workspace (C-4.11):
/// two tabs (Master Data grids / Inventory Batches grid), cell
/// editing, keyboard navigation, TSV paste, TOTAL batch cost with
/// the live calculated unit cost, validate → preview → confirm →
/// results, BD-16 batch gating for pharmacists, entry preservation,
/// and Arabic rendering of both tabs. C-4.11.2: the category and
/// medicine columns are ordinary text cells — the typed name is
/// resolved to an existing/session reference at validation
/// (case-insensitive; unknown or ambiguous names are rejected with
/// a clear page-level error and never create records).
///
/// TextField order inside a grid card follows the grid columns.
/// Medicines (11 per row): name, category, generic, brand,
/// manufacturer, strength, dosageForm, baseUnit, reorder, barcode,
/// notes (the status dropdown renders no TextField). Batches
/// (5 per row): medicine, batchNumber, quantity, totalPurchaseCost,
/// expiryDate.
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
  late User pharmacist;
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
    final pharmacistRole = await db
        .into(db.roles)
        .insertReturning(
          RolesCompanion(
            id: drift.Value(UuidGenerator.v4()),
            name: const drift.Value(RoleName.pharmacist),
          ),
        );
    pharmacist = await db
        .into(db.users)
        .insertReturning(
          UsersCompanion(
            id: drift.Value(UuidGenerator.v4()),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value(pharmacistRole.id),
            name: const drift.Value('Pharmacist'),
            username: const drift.Value('pharmacist'),
            passwordHash: const drift.Value('hash'),
          ),
        );
    seededCategoryId = UuidGenerator.v4();
    await db.into(db.categories).insert(
          CategoriesCompanion(
            id: drift.Value(seededCategoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('Seeded'),
          ),
        );
    seededMedicineId = UuidGenerator.v4();
    await db.into(db.medicines).insert(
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

  Future<void> pumpPage(
    WidgetTester tester, {
    required Locale locale,
    User? user,
  }) async {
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
              AuthState(currentUser: user ?? admin, currentPharmacy: pharmacy),
            ),
          ),
        ],
        child: MaterialApp(
          locale: locale,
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

  Finder sectionCard(String title) => find.ancestor(
    of: find.text(title),
    matching: find.byType(Card),
  );

  Finder sectionFields(String title) => find.descendant(
    of: sectionCard(title),
    matching: find.byType(TextField),
  );

  Future<void> addRow(WidgetTester tester, String sectionTitle) async {
    await tester.tap(
      find.descendant(
        of: sectionCard(sectionTitle),
        matching: find.text('Add row'),
      ),
    );
    await settle(tester);
  }

  Future<void> openBatchesTab(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(Tab, 'Inventory Batches'));
    await settle(tester);
  }

  Future<void> openMasterDataTab(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(Tab, 'Master Data'));
    await settle(tester);
  }

  /// Serves [text] to the next Clipboard.getData calls.
  void mockClipboard(WidgetTester tester, String text) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.getData') {
          return <String, dynamic>{'text': text};
        }
        return null;
      },
    );
  }

  Future<void> pasteFromClipboard(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  bool textFieldHasFocus(WidgetTester tester, Finder field) =>
      tester.widget<TextField>(field).focusNode?.hasFocus ?? false;

  String fieldText(WidgetTester tester, Finder field) =>
      tester.widget<TextField>(field).controller?.text ?? '';

  /// A cell is "marked" when an ancestor Container carries the
  /// grid's error tint (Colors.red.shade50).
  Finder errorTintedAncestor(Finder field) => find.ancestor(
    of: field,
    matching: find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).color == Colors.red.shade50,
    ),
  );

  testWidgets('EN admin: full session across both tabs — category, '
      'medicine and batch rows validate, preview, confirm and commit',
      (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    // Tab A — Categories: add a row and name it.
    await addRow(tester, 'Categories');
    await tester.enterText(sectionFields('Categories').first, 'Analgesics');
    await settle(tester);

    // Tab A — Medicines: the initial row — name, form, unit. (No
    // price field exists: Automatic Selling Price derives it.)
    // The category is typed as text and resolves to the session
    // category at validation (C-4.11.2).
    final medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(0), 'Cetirizine');
    await tester.enterText(medFields.at(1), 'Analgesics');
    await tester.enterText(medFields.at(6), 'Tablet');
    await tester.enterText(medFields.at(7), 'tablet');

    // Tab B — Batches: add a row for the session medicine, typed
    // by name in lower case (resolution is case-insensitive). The
    // cost field takes the TOTAL: 50 units for 175.00 total is a
    // unit cost of 3.50, shown live in the calculated cell.
    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    final batchFields = sectionFields('Inventory Batches');
    await tester.enterText(batchFields.at(0), 'cetirizine');
    await tester.enterText(batchFields.at(1), 'B-100');
    await tester.enterText(batchFields.at(2), '50');
    await tester.enterText(batchFields.at(3), '175.00');
    await tester.enterText(batchFields.at(4), '2027-01-31');
    await settle(tester);
    expect(
      find.descendant(
        of: sectionCard('Inventory Batches'),
        matching: find.text('SDG3.50'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Validate'));
    await settle(tester);

    // Preview panel with the brief's counts, the batch's entered
    // TOTAL and its computed UNIT cost, and the price preview.
    expect(find.text('Preview'), findsOneWidget);
    expect(find.text('Batch row 1 — B-100'), findsOneWidget);
    expect(find.text('SDG175.00'), findsOneWidget);
    expect(find.text('Price preview'), findsOneWidget);
    expect(find.text('Calculated selling price'), findsOneWidget);
    expect(find.text('Total medicine rows'), findsOneWidget);
    expect(find.text('Valid medicine rows'), findsOneWidget);
    expect(find.text('New categories'), findsOneWidget);
    expect(find.text('Valid batch rows'), findsOneWidget);
    expect(find.text('Ready'), findsWidgets);

    await tester.tap(find.text('Confirm and Save'));
    await settle(tester);

    expect(find.text('Bulk Entry Result'), findsOneWidget);
    expect(find.text('Medicines created'), findsOneWidget);
    expect(find.text('Categories created'), findsOneWidget);
    expect(find.text('Batches created'), findsOneWidget);

    await tester.tap(find.text('Close'));
    await settle(tester);

    // Database state reflects the commit.
    final meds = await db.select(db.medicines).get();
    expect(meds.where((m) => m.name == 'Cetirizine'), hasLength(1));
    // Priced by the commit-time recalculation: WAC 350 x 1.30 = 455.
    expect(
      meds.singleWhere((m) => m.name == 'Cetirizine').sellingPrice,
      455,
    );
    final cats = await db.select(db.categories).get();
    expect(cats.where((c) => c.name == 'Analgesics'), hasLength(1));
    final batches = await db.select(db.batches).get();
    expect(batches, hasLength(1));
    // The database stores the computed UNIT cost (3.50), not the
    // entered total.
    expect(batches.single.purchasePrice, 350);

    // Entries are preserved after the commit (back on Tab A) —
    // including the typed category text.
    await openMasterDataTab(tester);
    expect(fieldText(tester, sectionFields('Medicines').at(0)), 'Cetirizine');
    expect(fieldText(tester, sectionFields('Medicines').at(1)), 'Analgesics');
    await unmountAndFlush(tester);
  });

  testWidgets('EN: validation surfaces per-row errors, marks the '
      'invalid cell, and the confirm action stays disabled',
      (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    // Feature A: a fully-empty row is now skipped, not validated.
    // Give the row a partial entry (category only) so it still
    // exercises per-row validation with the name missing.
    await tester.enterText(sectionFields('Medicines').at(1), 'Analgesics');

    await tester.tap(find.text('Validate'));
    await settle(tester);

    expect(find.text('Medicine name is missing.'), findsWidgets);
    expect(find.text('Invalid medicine rows'), findsOneWidget);
    // The offending cell itself is marked with the error tint.
    expect(
      errorTintedAncestor(sectionFields('Medicines').first),
      findsWidgets,
    );
    final confirm = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Confirm and Save'),
    );
    expect(confirm.onPressed, isNull);
    await unmountAndFlush(tester);
  });

  testWidgets('EN: add / duplicate / remove rows in each grid',
      (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    // Medicines start with one row (11 text fields).
    expect(sectionFields('Medicines'), findsNWidgets(11));
    await addRow(tester, 'Medicines');
    expect(sectionFields('Medicines'), findsNWidgets(22));

    // The medicines grid is wider than the viewport: scroll it to
    // the end so the actions column is tappable. The grid's
    // Scrollable is the one with a real scroll extent (the status
    // dropdown inside the grid carries a Scrollable of its own,
    // with zero extent).
    final scrollables = tester
        .stateList<ScrollableState>(
          find.descendant(
            of: sectionCard('Medicines'),
            matching: find.byType(Scrollable),
          ),
        )
        .toList();
    final medicinesScrollable = scrollables.reduce(
      (a, b) =>
          a.position.maxScrollExtent >= b.position.maxScrollExtent ? a : b,
    );
    medicinesScrollable.position.jumpTo(
      medicinesScrollable.position.maxScrollExtent,
    );
    await tester.pump();

    // Duplicate the first medicine row.
    await tester.tap(
      find.descendant(
        of: sectionCard('Medicines'),
        matching: find.byTooltip('Duplicate row'),
      ).first,
    );
    await settle(tester);
    expect(sectionFields('Medicines'), findsNWidgets(33));

    // Remove the last medicine row.
    await tester.tap(
      find.descendant(
        of: sectionCard('Medicines'),
        matching: find.byTooltip('Remove row'),
      ).last,
    );
    await settle(tester);
    expect(sectionFields('Medicines'), findsNWidgets(22));

    // Categories add/duplicate/remove (1 text field per row).
    await addRow(tester, 'Categories');
    expect(sectionFields('Categories'), findsNWidgets(1));
    await tester.tap(
      find.descendant(
        of: sectionCard('Categories'),
        matching: find.byTooltip('Duplicate row'),
      ),
    );
    await settle(tester);
    expect(sectionFields('Categories'), findsNWidgets(2));
    await tester.tap(
      find.descendant(
        of: sectionCard('Categories'),
        matching: find.byTooltip('Remove row'),
      ).first,
    );
    await settle(tester);
    expect(sectionFields('Categories'), findsNWidgets(1));

    // Batches add/remove on Tab B (5 text fields per row).
    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    expect(sectionFields('Inventory Batches'), findsNWidgets(5));
    await tester.tap(
      find.descendant(
        of: sectionCard('Inventory Batches'),
        matching: find.byTooltip('Remove row'),
      ),
    );
    await settle(tester);
    expect(sectionFields('Inventory Batches'), findsNothing);
    expect(find.text('No rows yet.'), findsWidgets);
    await unmountAndFlush(tester);
  });

  testWidgets('EN: keyboard navigation — Tab / Shift+Tab move '
      'cell-to-cell, Enter appends a row, arrows move within a column',
      (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    final medFields = sectionFields('Medicines');
    await tester.tap(medFields.at(0));
    await tester.pump();
    expect(textFieldHasFocus(tester, medFields.at(0)), isTrue);

    // Tab: name -> category text cell (an ordinary cell since
    // C-4.11.2 — no popup opens, focus just moves).
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(textFieldHasFocus(tester, sectionFields('Medicines').at(1)), isTrue);

    // Tab: category -> generic name.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(textFieldHasFocus(tester, sectionFields('Medicines').at(2)), isTrue);

    // Shift+Tab: back to the category cell.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(textFieldHasFocus(tester, sectionFields('Medicines').at(1)), isTrue);

    // Enter on the last (only) row appends a row and focuses the
    // same column of the new row.
    await tester.tap(sectionFields('Medicines').at(0));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump();
    expect(sectionFields('Medicines'), findsNWidgets(22));
    expect(textFieldHasFocus(tester, sectionFields('Medicines').at(11)), isTrue);

    // ArrowDown / ArrowUp move within the strength column.
    await tester.tap(sectionFields('Medicines').at(5));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(textFieldHasFocus(tester, sectionFields('Medicines').at(16)), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(textFieldHasFocus(tester, sectionFields('Medicines').at(5)), isTrue);

    // Tab B: the medicine cell is an ordinary text cell too —
    // Tab moves medicine -> batch number, and Enter on the last
    // row appends a batch row focused on its medicine cell.
    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    final batchFields = sectionFields('Inventory Batches');
    await tester.tap(batchFields.at(0));
    await tester.pump();
    expect(textFieldHasFocus(tester, batchFields.at(0)), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      textFieldHasFocus(tester, sectionFields('Inventory Batches').at(1)),
      isTrue,
    );
    await tester.tap(sectionFields('Inventory Batches').at(0));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump();
    expect(sectionFields('Inventory Batches'), findsNWidgets(10));
    expect(
      textFieldHasFocus(tester, sectionFields('Inventory Batches').at(5)),
      isTrue,
    );
    await unmountAndFlush(tester);
  });

  testWidgets('EN: Ctrl+V distributes TSV into the grids from the '
      'focused cell', (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    // Categories: single-column multi-line paste.
    await addRow(tester, 'Categories');
    await addRow(tester, 'Categories');
    await tester.tap(sectionFields('Categories').first);
    await tester.pump();
    mockClipboard(tester, 'Analgesics\nAntibiotics');
    await pasteFromClipboard(tester);
    expect(fieldText(tester, sectionFields('Categories').at(0)), 'Analgesics');
    expect(fieldText(tester, sectionFields('Categories').at(1)), 'Antibiotics');

    // Medicines: a 2x2 block starting at the strength cell.
    await addRow(tester, 'Medicines');
    await tester.tap(sectionFields('Medicines').at(5));
    await tester.pump();
    mockClipboard(tester, '250mg\tCapsule\n500mg\tTablet');
    await pasteFromClipboard(tester);
    expect(fieldText(tester, sectionFields('Medicines').at(5)), '250mg');
    expect(fieldText(tester, sectionFields('Medicines').at(6)), 'Capsule');
    expect(fieldText(tester, sectionFields('Medicines').at(16)), '500mg');
    expect(fieldText(tester, sectionFields('Medicines').at(17)), 'Tablet');

    // Medicines: a name + category pair pasted as text — the
    // category lands verbatim and is resolved at validation.
    await tester.tap(sectionFields('Medicines').at(0));
    await tester.pump();
    mockClipboard(tester, 'Cetirizine\tAnalgesics');
    await pasteFromClipboard(tester);
    expect(fieldText(tester, sectionFields('Medicines').at(0)), 'Cetirizine');
    expect(fieldText(tester, sectionFields('Medicines').at(1)), 'Analgesics');

    // Batches: the medicine name pasted as text, then quantity +
    // total across adjacent cells; the calculated unit cost
    // follows (1875.00 / 100 = 18.75).
    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    await tester.tap(sectionFields('Inventory Batches').at(0));
    await tester.pump();
    mockClipboard(tester, 'SeededMed');
    await pasteFromClipboard(tester);
    expect(fieldText(tester, sectionFields('Inventory Batches').at(0)),
        'SeededMed');
    await tester.tap(sectionFields('Inventory Batches').at(2));
    await tester.pump();
    mockClipboard(tester, '100\t1875.00');
    await pasteFromClipboard(tester);
    expect(fieldText(tester, sectionFields('Inventory Batches').at(2)), '100');
    expect(
      fieldText(tester, sectionFields('Inventory Batches').at(3)),
      '1875.00',
    );
    expect(
      find.descendant(
        of: sectionCard('Inventory Batches'),
        matching: find.text('SDG18.75'),
      ),
      findsOneWidget,
    );
    await unmountAndFlush(tester);
  });

  testWidgets('EN admin: a batch for an existing medicine commits '
      'with the computed unit cost stored and the price recalculated',
      (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    final batchFields = sectionFields('Inventory Batches');
    await tester.enterText(batchFields.at(0), 'SeededMed');
    await tester.enterText(batchFields.at(1), 'E-900');
    await tester.enterText(batchFields.at(2), '10');
    await tester.enterText(batchFields.at(3), '250.00');
    await tester.enterText(batchFields.at(4), '2028-03-31');
    await settle(tester);

    await tester.tap(find.text('Validate'));
    await settle(tester);
    await tester.tap(find.text('Confirm and Save'));
    await settle(tester);
    expect(find.text('Bulk Entry Result'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester);

    final batches = await db.select(db.batches).get();
    expect(batches, hasLength(1));
    expect(batches.single.medicineId, seededMedicineId);
    expect(batches.single.purchasePrice, 2500); // unit 25.00 stored
    // The seeded medicine is repriced from its new cost basis:
    // WAC 25.00 x 1.30 = 32.50.
    final med = await (db.select(db.medicines)
          ..where((m) => m.id.equals(seededMedicineId)))
        .getSingle();
    expect(med.sellingPrice, 3250);
    await unmountAndFlush(tester);
  });

  testWidgets('EN: an invalid expiry date marks the expiry cell and '
      'shows the row issue', (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    final batchFields = sectionFields('Inventory Batches');
    await tester.enterText(batchFields.at(0), 'SeededMed');
    await tester.enterText(batchFields.at(1), 'B-BAD');
    await tester.enterText(batchFields.at(2), '10');
    await tester.enterText(batchFields.at(3), '100.00');
    await tester.enterText(batchFields.at(4), '2026-02-31');
    await settle(tester);

    await tester.tap(find.text('Validate'));
    await settle(tester);

    // The expiry cell is marked; the issue text shows under the
    // row; the status chip reads Invalid.
    expect(errorTintedAncestor(batchFields.at(4)), findsWidgets);
    expect(
      find.text('The expiry date is invalid (use yyyy-MM-dd).'),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: sectionCard('Inventory Batches'),
        matching: find.text('Invalid'),
      ),
      findsWidgets,
    );
    final confirm = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Confirm and Save'),
    );
    expect(confirm.onPressed, isNull);
    expect(await db.select(db.batches).get(), isEmpty);
    await unmountAndFlush(tester);
  });

  testWidgets('EN pharmacist: batch entries preview but the BD-16 '
      'notice blocks confirmation', (tester) async {
    await pumpPage(tester, locale: const Locale('en'), user: pharmacist);

    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    final batchFields = sectionFields('Inventory Batches');
    await tester.enterText(batchFields.at(0), 'SeededMed');
    await tester.enterText(batchFields.at(1), 'B-200');
    await tester.enterText(batchFields.at(2), '25');
    // TOTAL cost (C-4.11): 25 units for 100.00 total.
    await tester.enterText(batchFields.at(3), '100.00');
    await tester.enterText(batchFields.at(4), '2027-05-31');

    await tester.tap(find.text('Validate'));
    await settle(tester);

    expect(
      find.text(
        'Batch creation requires an Admin account — the batches in '
        'this session will block the submission.',
      ),
      findsOneWidget,
    );
    final confirm = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Confirm and Save'),
    );
    expect(confirm.onPressed, isNull);
    expect(await db.select(db.batches).get(), isEmpty);
    await unmountAndFlush(tester);
  });

  testWidgets('EN pharmacist: catalogue-only session has no BD-16 '
      'notice and confirm stays enabled', (tester) async {
    await pumpPage(tester, locale: const Locale('en'), user: pharmacist);

    final medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(0), 'Loratadine');
    await tester.enterText(medFields.at(1), 'Seeded');
    await tester.enterText(medFields.at(6), 'Tablet');
    await tester.enterText(medFields.at(7), 'tablet');

    await tester.tap(find.text('Validate'));
    await settle(tester);

    expect(find.textContaining('Batch creation requires'), findsNothing);
    final confirm = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Confirm and Save'),
    );
    expect(confirm.onPressed, isNotNull);

    await tester.tap(find.text('Confirm and Save'));
    await settle(tester);
    expect(find.text('Bulk Entry Result'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester);
    final meds = await db.select(db.medicines).get();
    expect(meds.where((m) => m.name == 'Loratadine'), hasLength(1));
    await unmountAndFlush(tester);
  });

  testWidgets('EN admin: rejected rows stay editable — fix and '
      'resubmit creates them; the saved row becomes a duplicate',
      (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    await addRow(tester, 'Categories');
    await tester.enterText(sectionFields('Categories').first, 'Analgesics');

    // Row 1 valid; row 2 missing its name (invalid).
    var medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(0), 'Cetirizine');
    await tester.enterText(medFields.at(6), 'Tablet');
    await tester.enterText(medFields.at(7), 'tablet');
    await addRow(tester, 'Medicines');
    medFields = sectionFields('Medicines');
    // Second row fields start after the first row's 11 fields.
    await tester.enterText(medFields.at(17), 'Tablet');
    await tester.enterText(medFields.at(18), 'tablet');

    // Both rows type the session category's name.
    await tester.enterText(medFields.at(1), 'Analgesics');
    await tester.enterText(medFields.at(12), 'Analgesics');

    await tester.tap(find.text('Validate'));
    await settle(tester);
    await tester.tap(find.text('Confirm and Save'));
    await settle(tester);

    expect(find.text('Bulk Entry Result'), findsOneWidget);
    expect(find.text('Rejected rows'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester);

    var meds = await db.select(db.medicines).get();
    expect(meds.where((m) => m.name == 'Cetirizine'), hasLength(1));

    // Fix row 2 in place (entries were preserved) and resubmit.
    medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(11), 'Fexofenadine');
    await tester.tap(find.text('Validate'));
    await settle(tester);
    await tester.tap(find.text('Confirm and Save'));
    await settle(tester);
    expect(find.text('Bulk Entry Result'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester);

    meds = await db.select(db.medicines).get();
    expect(meds.where((m) => m.name == 'Fexofenadine'), hasLength(1));
    // No double-creation of the first row.
    expect(meds.where((m) => m.name == 'Cetirizine'), hasLength(1));
    await unmountAndFlush(tester);
  });

  testWidgets('EN: typed category names resolve — the session '
      'category in lower case and the existing category in upper '
      'case both commit, and typing creates nothing extra',
      (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    await addRow(tester, 'Categories');
    await tester.enterText(sectionFields('Categories').first, 'Analgesics');

    // Row 1: category typed in lower case -> the session category.
    var medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(0), 'Cetirizine');
    await tester.enterText(medFields.at(1), 'analgesics');
    await tester.enterText(medFields.at(6), 'Tablet');
    await tester.enterText(medFields.at(7), 'tablet');
    // Row 2: category typed in upper case -> the seeded category.
    await addRow(tester, 'Medicines');
    medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(11), 'Loratadine');
    await tester.enterText(medFields.at(12), 'SEEDED');
    await tester.enterText(medFields.at(17), 'Tablet');
    await tester.enterText(medFields.at(18), 'tablet');

    await tester.tap(find.text('Validate'));
    await settle(tester);
    await tester.tap(find.text('Confirm and Save'));
    await settle(tester);
    expect(find.text('Bulk Entry Result'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester);

    // Exactly one new category exists — the session row; the
    // typed names created nothing.
    final cats = await db.select(db.categories).get();
    expect(cats, hasLength(2));
    final analgesics = cats.singleWhere((c) => c.name == 'Analgesics');
    final meds = await db.select(db.medicines).get();
    expect(
      meds.singleWhere((m) => m.name == 'Cetirizine').categoryId,
      analgesics.id,
    );
    expect(
      meds.singleWhere((m) => m.name == 'Loratadine').categoryId,
      seededCategoryId,
    );
    await unmountAndFlush(tester);
  });

  testWidgets('EN: unknown category and unknown medicine names '
      'are rejected with clear errors — the valid rows of the '
      'session still commit and the bad rows write nothing',
      (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    // Medicine row 1: an unknown category name.
    var medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(0), 'Cetirizine');
    await tester.enterText(medFields.at(1), 'NoSuchCategory');
    await tester.enterText(medFields.at(6), 'Tablet');
    await tester.enterText(medFields.at(7), 'tablet');
    // Medicine row 2: valid (existing category).
    await addRow(tester, 'Medicines');
    medFields = sectionFields('Medicines');
    await tester.enterText(medFields.at(11), 'Loratadine');
    await tester.enterText(medFields.at(12), 'Seeded');
    await tester.enterText(medFields.at(17), 'Tablet');
    await tester.enterText(medFields.at(18), 'tablet');

    // Batch row 1: an unknown medicine name. Batch row 2: the
    // existing medicine, typed in lower case.
    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    await addRow(tester, 'Inventory Batches');
    final batchFields = sectionFields('Inventory Batches');
    await tester.enterText(batchFields.at(0), 'GhostMed');
    await tester.enterText(batchFields.at(1), 'B-GHOST');
    await tester.enterText(batchFields.at(2), '10');
    await tester.enterText(batchFields.at(3), '100.00');
    await tester.enterText(batchFields.at(4), '2027-01-31');
    await tester.enterText(batchFields.at(5), 'seededmed');
    await tester.enterText(batchFields.at(6), 'B-OK');
    await tester.enterText(batchFields.at(7), '10');
    await tester.enterText(batchFields.at(8), '100.00');
    await tester.enterText(batchFields.at(9), '2027-01-31');

    await tester.tap(find.text('Validate'));
    await settle(tester);

    // Clear, specific errors name the typed text, and the
    // offending cells are marked (batch side first — still on
    // Tab B; the category side is checked on Tab A below).
    expect(find.text('Unknown medicine: GhostMed'), findsWidgets);
    expect(
      errorTintedAncestor(sectionFields('Inventory Batches').at(0)),
      findsWidgets,
    );
    await openMasterDataTab(tester);
    expect(find.text('Unknown category: NoSuchCategory'), findsWidgets);
    expect(
      errorTintedAncestor(sectionFields('Medicines').at(1)),
      findsWidgets,
    );

    // The valid rows still commit; the results dialog repeats
    // the resolution errors for the rejected rows.
    await tester.tap(find.text('Confirm and Save'));
    await settle(tester);
    expect(find.text('Bulk Entry Result'), findsOneWidget);
    expect(find.text('Unknown category: NoSuchCategory'), findsOneWidget);
    expect(find.text('Unknown medicine: GhostMed'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester);

    // Zero writes for the bad rows: no Cetirizine, no
    // 'NoSuchCategory' category, exactly one batch (the valid
    // one, on the seeded medicine).
    final meds = await db.select(db.medicines).get();
    expect(meds.where((m) => m.name == 'Cetirizine'), isEmpty);
    expect(meds.where((m) => m.name == 'Loratadine'), hasLength(1));
    final cats = await db.select(db.categories).get();
    expect(cats.where((c) => c.name == 'NoSuchCategory'), isEmpty);
    expect(cats, hasLength(1));
    final batches = await db.select(db.batches).get();
    expect(batches, hasLength(1));
    expect(batches.single.medicineId, seededMedicineId);
    expect(batches.single.batchNumber, 'B-OK');
    await unmountAndFlush(tester);
  });

  testWidgets('EN: an ambiguous medicine name — two existing '
      'medicines share it — is rejected and writes nothing',
      (tester) async {
    // A second existing medicine with the seeded one's name.
    await db.into(db.medicines).insert(
          MedicinesCompanion(
            id: drift.Value(UuidGenerator.v4()),
            pharmacyId: drift.Value(pharmacy.id),
            categoryId: drift.Value(seededCategoryId),
            name: const drift.Value('SeededMed'),
            strength: const drift.Value('500mg'),
            dosageForm: const drift.Value('Capsule'),
            baseUnit: const drift.Value('capsule'),
            sellingPrice: const drift.Value(2000),
          ),
        );
    await pumpPage(tester, locale: const Locale('en'));

    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    final batchFields = sectionFields('Inventory Batches');
    await tester.enterText(batchFields.at(0), 'SeededMed');
    await tester.enterText(batchFields.at(1), 'B-AMB');
    await tester.enterText(batchFields.at(2), '10');
    await tester.enterText(batchFields.at(3), '100.00');
    await tester.enterText(batchFields.at(4), '2027-01-31');

    await tester.tap(find.text('Validate'));
    await settle(tester);

    expect(
      find.text(
        'Ambiguous medicine: SeededMed matches more than one medicine',
      ),
      findsWidgets,
    );
    expect(errorTintedAncestor(batchFields.at(0)), findsWidgets);
    // Nothing is committable, so Confirm stays disabled and no
    // batch is written.
    final confirm = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Confirm and Save'),
    );
    expect(confirm.onPressed, isNull);
    expect(await db.select(db.batches).get(), isEmpty);
    await unmountAndFlush(tester);
  });

  testWidgets('EN: typing in the category and medicine cells '
      'never opens a popup or search overlay', (tester) async {
    await pumpPage(tester, locale: const Locale('en'));

    // The category cell is a plain text field: typing goes into
    // the cell and no overlay appears.
    await tester.enterText(sectionFields('Medicines').at(1), 'Seed');
    await settle(tester);
    expect(fieldText(tester, sectionFields('Medicines').at(1)), 'Seed');
    expect(
      find.byKey(const ValueKey('searchable-dropdown-search')),
      findsNothing,
    );
    expect(find.text('No categories found'), findsNothing);
    expect(find.text('Search…'), findsNothing);

    await openBatchesTab(tester);
    await addRow(tester, 'Inventory Batches');
    await tester.enterText(
      sectionFields('Inventory Batches').at(0),
      'Seed',
    );
    await settle(tester);
    expect(
      fieldText(tester, sectionFields('Inventory Batches').at(0)),
      'Seed',
    );
    expect(
      find.byKey(const ValueKey('searchable-dropdown-search')),
      findsNothing,
    );
    expect(find.text('No medicines found'), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountAndFlush(tester);
  });

  testWidgets('AR: both tabs render localized and RTL without '
      'exceptions', (tester) async {
    await pumpPage(tester, locale: const Locale('ar'));

    expect(find.text('الإدخال الجماعي'), findsOneWidget);
    expect(find.text('البيانات الأساسية'), findsOneWidget); // Master Data tab
    expect(find.text('التصنيفات'), findsOneWidget);
    expect(find.text('الأدوية'), findsOneWidget);
    expect(find.text('دفعات المخزون'), findsOneWidget); // Batches tab
    expect(find.text('التحقق'), findsOneWidget);

    // Switch to the batches tab and add a row: the grid headers
    // render in Arabic too.
    await tester.tap(find.widgetWithText(Tab, 'دفعات المخزون'));
    await settle(tester);
    await tester.tap(
      find.descendant(
        of: sectionCard('دفعات المخزون'),
        matching: find.text('إضافة صف'),
      ),
    );
    await settle(tester);
    expect(find.text('إجمالي تكلفة الشراء'), findsWidgets);
    expect(find.text('تكلفة شراء الوحدة (محسوبة)'), findsWidgets);
    expect(tester.takeException(), isNull);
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
