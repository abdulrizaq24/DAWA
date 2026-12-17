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
import 'package:pharmacy_flutter/ui/sales/sales_page.dart';

/// C-10 POS mobile layout coverage.
///
/// Below 600 px of available width the POS must drop the desktop
/// two-pane Row: a single catalog column, a pinned bottom cart
/// bar, and the SAME cart panel hosted in a modal bottom sheet
/// (steppers, payment section and the PIN-gated checkout button
/// included). These tests pin that structure at phone sizes in
/// English and Arabic; the desktop layout and all sale behaviour
/// stay pinned by the C-5.2 / transfer-reference / E8 suites.
void main() {
  const pharmacyId = 'ph-c10';
  const categoryId = 'cat-c10';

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
            name: drift.Value('C10 Pharmacy'),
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
            name: drift.Value('Sara Cashier'),
            username: drift.Value('sara'),
            passwordHash: drift.Value('hash'),
          ),
        );
    userRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();

    for (final (id, name, form, strength, price, qty) in [
      ('med-t', 'Alpha Tablets', 'Tablet', '500mg', 100.0, 10.0),
      ('med-c', 'Beta Capsules', 'Capsule', null, 50.0, 5.0),
      ('med-s', 'Gamma Syrup', 'Syrup', '100ml', 75.0, 8.0),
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
              strength: strength == null
                  ? const drift.Value.absent()
                  : drift.Value(strength),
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
              batchNumber: drift.Value('B-$id'),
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
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Widget app({Locale locale = const Locale('en')}) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        authStateProvider.overrideWith(
          (ref) => FixedAuthNotifier(
            ref,
            AuthState(currentUser: userRow, currentPharmacy: pharmacyRow),
          ),
        ),
      ],
      child: MaterialApp(
        locale: locale,
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const SalesPage(),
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

  Future<void> pumpPos(
    WidgetTester tester, {
    required Size size,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(locale: locale));
    await settle(tester);
    expect(tester.takeException(), isNull);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('360x800 EN: single column, bottom cart bar, sheet checkout', (
    tester,
  ) async {
    await pumpPos(tester, size: const Size(360, 800));

    // Single column: catalog grid is on screen, and there is NO
    // side cart pane — the checkout button only exists inside the
    // sheet, so it must be absent before the sheet opens.
    expect(find.byType(GridView), findsOneWidget);
    expect(find.text('Alpha Tablets'), findsOneWidget);
    expect(find.text('PAY NOW'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);

    // The pinned bottom bar: grand-total label and the cart
    // button carrying the (empty) item count.
    expect(find.text('TOTAL:'), findsOneWidget);
    expect(find.text('Cart (0)'), findsOneWidget);

    // Opening the cart shows the same cart panel: payment section
    // and the checkout button.
    await tester.tap(find.text('Cart (0)'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('Payment Method'), findsOneWidget);
    expect(find.text('PAY NOW'), findsOneWidget);
    await disposePage(tester);
  });

  testWidgets('390x844 EN: add to cart, sheet steppers stay live', (
    tester,
  ) async {
    await pumpPos(tester, size: const Size(390, 844));

    await tester.tap(find.text('Alpha Tablets'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    // The bottom bar's button reflects the cart immediately.
    expect(find.text('Cart (1)'), findsOneWidget);

    await tester.tap(find.text('Cart (1)'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(BottomSheet), findsOneWidget);
    // Bar button + sheet header both carry the count now.
    expect(find.text('Cart (1)'), findsNWidgets(2));
    // Grid cell + sheet line item both show the medicine.
    expect(find.text('Alpha Tablets'), findsNWidgets(2));
    expect(find.text('PAY NOW'), findsOneWidget);

    // The sheet is live, not a snapshot: the quantity stepper
    // updates the line inside the sheet.
    await tester.tap(find.byTooltip('Increase quantity'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('2'), findsOneWidget);
    await disposePage(tester);
  });

  testWidgets('360x800 AR: RTL phone layout and sheet render clean', (
    tester,
  ) async {
    await pumpPos(
      tester,
      size: const Size(360, 800),
      locale: const Locale('ar'),
    );

    expect(find.byType(GridView), findsOneWidget);
    expect(find.text('PAY NOW'), findsNothing);
    expect(find.text('سلة المشتريات (0)'), findsOneWidget);

    await tester.tap(find.text('سلة المشتريات (0)'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('طريقة الدفع'), findsOneWidget);
    expect(find.text('إتمام الدفع الآن'), findsOneWidget);
    await disposePage(tester);
  });
}

/// An [AuthNotifier] pinned to a fixed signed-in state (same
/// pattern as the C-5.2 harness).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}
