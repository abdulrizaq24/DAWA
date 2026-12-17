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
import 'package:pharmacy_flutter/ui/purchases/purchases_page.dart';

/// C-5.5 Purchases & Receiving visual redesign coverage: the four
/// KPI cards count the UNFILTERED PO snapshot with the milestone's
/// status definitions; the toolbar filters (search / status / date
/// range) are client-side over the same snapshot; the row actions
/// stay exactly the pre-redesign Receive/Cancel pair under the same
/// visibility rules (Receive on ordered + partially received, Cancel
/// Admin-only on draft + ordered + partially received).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-c55';

  late AppDatabase db;
  late Pharmacy pharmacyRow;
  late User adminRow;
  late User pharmacistRow;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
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
            name: drift.Value('C55 Pharmacy'),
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
            id: drift.Value('user-pharm'),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-pharmacist'),
            name: drift.Value('Pharmacist'),
            username: drift.Value('pharm'),
            passwordHash: drift.Value('hash'),
          ),
        );
    adminRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();
    pharmacistRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-pharm'))).getSingle();

    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value('cat-c55'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: const drift.Value('med-c55'),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: const drift.Value('cat-c55'),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(100),
            ),
          ),
        );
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
        .into(db.suppliers)
        .insert(
          const SuppliersCompanion(
            id: drift.Value('sup-2'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('Delta Medical'),
          ),
        );

    // Six POs covering the KPI definitions: Total 6, Pending 3
    // (ordered x2 + partiallyReceived), Received 1, Cancelled 1
    // (partiallyReceivedAndCancelled). PO-006 is dated 40 days ago
    // and carries a searchable note; the rest are dated today.
    final todayMs = DateTime.now().millisecondsSinceEpoch;
    final oldMs = DateTime.now()
        .subtract(const Duration(days: 40))
        .millisecondsSinceEpoch;
    final seeds = <(String, String, PurchaseStatus, String, int, String?)>[
      ('po-1', 'PO-001', PurchaseStatus.draft, 'sup-1', todayMs, null),
      ('po-2', 'PO-002', PurchaseStatus.ordered, 'sup-1', todayMs, null),
      ('po-3', 'PO-003', PurchaseStatus.ordered, 'sup-2', todayMs, null),
      (
        'po-4',
        'PO-004',
        PurchaseStatus.partiallyReceived,
        'sup-1',
        todayMs,
        null,
      ),
      ('po-5', 'PO-005', PurchaseStatus.received, 'sup-1', todayMs, null),
      (
        'po-6',
        'PO-006',
        PurchaseStatus.partiallyReceivedAndCancelled,
        'sup-1',
        oldMs,
        'REF-XYZ-991',
      ),
    ];
    for (final (id, number, status, supplierId, dateMs, notes) in seeds) {
      await db
          .into(db.purchases)
          .insert(
            PurchasesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              supplierId: drift.Value(supplierId),
              createdById: const drift.Value('user-admin'),
              purchaseNumber: drift.Value(number),
              status: drift.Value(status),
              purchaseDate: drift.Value(dateMs),
              totalAmount: drift.Value(
                ScaledValueConverter.moneyToStorage(250),
              ),
              notes: drift.Value(notes),
            ),
          );
      await db
          .into(db.purchaseItems)
          .insert(
            PurchaseItemsCompanion(
              id: drift.Value('item-$id'),
              purchaseId: drift.Value(id),
              medicineId: const drift.Value('med-c55'),
              orderedQuantity: drift.Value(
                ScaledValueConverter.quantityToStorage(5),
              ),
              unitCost: drift.Value(ScaledValueConverter.moneyToStorage(50)),
              totalCost: drift.Value(
                ScaledValueConverter.moneyToStorage(250),
              ),
            ),
          );
    }
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    required User user,
    Size size = const Size(1600, 1100),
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
              AuthState(currentUser: user, currentPharmacy: pharmacyRow),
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
          home: PurchasesPage(),
        ),
      ),
    );
    await settle(tester);
  }

  void expectKpi(String label, String value) {
    final card = find
        .ancestor(of: find.text(label), matching: find.byType(Material))
        .first;
    expect(
      find.descendant(of: card, matching: find.text(value)),
      findsOneWidget,
      reason: 'KPI "$label" should show $value',
    );
  }

  testWidgets('KPI cards count the unfiltered snapshot by status', (
    tester,
  ) async {
    await pumpPage(tester, user: adminRow);
    expectKpi('Total Purchase Orders', '6');
    expectKpi('Pending Receipts', '3');
    expectKpi('Received Orders', '1');
    expectKpi('Cancelled Orders', '1');
    // All six rows listed under All Dates / All Status.
    for (final number in [
      'PO-001',
      'PO-002',
      'PO-003',
      'PO-004',
      'PO-005',
      'PO-006',
    ]) {
      expect(find.text(number), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('search narrows rows by PO number, supplier, and notes', (
    tester,
  ) async {
    await pumpPage(tester, user: adminRow);
    final field = find.byType(TextField);

    await tester.enterText(field, '003');
    await settle(tester);
    expect(find.text('PO-003'), findsOneWidget);
    expect(find.text('PO-001'), findsNothing);
    // KPIs are computed over the unfiltered snapshot.
    expectKpi('Total Purchase Orders', '6');

    await tester.enterText(field, 'delta');
    await settle(tester);
    expect(find.text('PO-003'), findsOneWidget);
    expect(find.text('PO-002'), findsNothing);

    // The reference search hits the PO notes.
    await tester.enterText(field, 'ref-xyz');
    await settle(tester);
    expect(find.text('PO-006'), findsOneWidget);
    expect(find.text('PO-003'), findsNothing);

    await tester.enterText(field, 'zzz-no-match');
    await settle(tester);
    expect(find.text('No data available.'), findsOneWidget);
    expect(find.text('PO-001'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('status filter narrows rows client-side', (tester) async {
    await pumpPage(tester, user: adminRow);

    await tester.tap(find.text('All Status'));
    await settle(tester);
    // 'Received' also appears as PO-005's row badge; the menu item
    // is the later match.
    await tester.tap(find.text('Received').last);
    await settle(tester);
    expect(find.text('PO-005'), findsOneWidget);
    expect(find.text('PO-002'), findsNothing);
    expect(find.text('PO-006'), findsNothing);
    // Filtering never changes the KPI counts.
    expectKpi('Total Purchase Orders', '6');
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('date-range filter narrows rows client-side', (tester) async {
    await pumpPage(tester, user: adminRow);
    expect(find.text('PO-006'), findsOneWidget);

    await tester.tap(find.text('All Dates'));
    await settle(tester);
    await tester.tap(find.text('7 Days'));
    await settle(tester);
    // PO-006 is 40 days old; the five today-dated POs remain.
    expect(find.text('PO-001'), findsOneWidget);
    expect(find.text('PO-005'), findsOneWidget);
    expect(find.text('PO-006'), findsNothing);
    expectKpi('Total Purchase Orders', '6');
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('row action icons follow the pre-redesign visibility rules', (
    tester,
  ) async {
    await pumpPage(tester, user: adminRow);
    // Receive: ordered x2 + partiallyReceived = 3 (not on the
    // received / cancelled / draft rows).
    expect(find.byTooltip('Receive Goods'), findsNWidgets(3));
    // Cancel (Admin): draft + ordered x2 + partiallyReceived = 4.
    expect(find.byTooltip('Cancel Purchase Order'), findsNWidgets(4));
    expect(tester.takeException(), isNull);
    await disposePage(tester);

    await pumpPage(tester, user: pharmacistRow);
    expect(find.byTooltip('Receive Goods'), findsNWidgets(3));
    // Cancel is Admin-only: hidden for the pharmacist.
    expect(find.byTooltip('Cancel Purchase Order'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  for (final size in [const Size(900, 600), const Size(1280, 800)]) {
    testWidgets(
      'no overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        await pumpPage(tester, user: adminRow, size: size);
        expect(find.text('Total Purchase Orders'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await disposePage(tester);
      },
    );
  }
}
