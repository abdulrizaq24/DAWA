import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/formatters.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/sales/sales_page.dart';

/// C-5.2 POS visual redesign coverage.
///
/// The redesign is presentation-only: these tests pin the new
/// chrome (header, dosage-form chip strip, pastel cards, live
/// change bar) AND that the behaviours it restyles — filtering,
/// add-to-cart, quantity steppers — still work exactly as before.
/// Business-logic coverage proper lives in the service tests and
/// the E8/receipt suites, which must stay green untouched.
void main() {
  const pharmacyId = 'ph-c52';
  const categoryId = 'cat-c52';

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
            name: drift.Value('C52 Pharmacy'),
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

    // Three stocked medicines across three dosage forms; two carry
    // a strength, one does not (its card falls back to the form).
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

  Widget app() {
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
      child: const MaterialApp(
        locale: Locale('en'),
        supportedLocales: [Locale('en'), Locale('ar')],
        localizationsDelegates: [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: SalesPage(),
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

  Future<void> pumpPos(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app());
    await settle(tester);
    expect(tester.takeException(), isNull);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  /// A chip in the filter strip (scoped to the strip's horizontal
  /// scroll view so grid/card texts with the same label don't
  /// collide).
  Finder chip(String label) => find.descendant(
    of: find.byType(SingleChildScrollView),
    matching: find.text(label),
  );

  testWidgets('header renders title, subtitle, pharmacy pill, user chip', (
    tester,
  ) async {
    await pumpPos(tester);
    expect(find.text('Point of Sale (POS)'), findsOneWidget);
    expect(
      find.text('Sell medicines, health products, and pharmacy items'),
      findsOneWidget,
    );
    // Pharmacy pill: name + the static offline indicator (the app
    // is offline-first; no connectivity state is being claimed).
    expect(find.text('C52 Pharmacy'), findsOneWidget);
    expect(find.text('Offline Mode'), findsOneWidget);
    expect(find.byTooltip('Notifications'), findsOneWidget);
    // User chip: the signed-in user's name next to the avatar.
    expect(find.text('Sara Cashier'), findsOneWidget);
    await disposePage(tester);
  });

  testWidgets('chip strip filters the grid client-side and All restores', (
    tester,
  ) async {
    await pumpPos(tester);
    // All + one chip per distinct dosage form in the snapshot.
    expect(chip('All Products'), findsOneWidget);
    expect(chip('Tablet'), findsOneWidget);
    expect(chip('Capsule'), findsOneWidget);
    expect(chip('Syrup'), findsOneWidget);
    expect(find.text('Alpha Tablets'), findsOneWidget);
    expect(find.text('Beta Capsules'), findsOneWidget);
    expect(find.text('Gamma Syrup'), findsOneWidget);

    await tester.tap(chip('Capsule'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Beta Capsules'), findsOneWidget);
    expect(find.text('Alpha Tablets'), findsNothing);
    expect(find.text('Gamma Syrup'), findsNothing);

    await tester.tap(chip('All Products'));
    await settle(tester);
    expect(find.text('Alpha Tablets'), findsOneWidget);
    expect(find.text('Beta Capsules'), findsOneWidget);
    expect(find.text('Gamma Syrup'), findsOneWidget);
    await disposePage(tester);
  });

  testWidgets('product card shows strength when present, form otherwise', (
    tester,
  ) async {
    await pumpPos(tester);
    expect(find.text('500mg'), findsOneWidget);
    expect(find.text('100ml'), findsOneWidget);
    // Beta has no strength: its card's second line is the form
    // (the chip strip shows 'Capsule' too, hence 2).
    expect(find.text('Capsule'), findsNWidgets(2));
    await disposePage(tester);
  });

  testWidgets('cart steppers still add, increment, and remove at zero', (
    tester,
  ) async {
    await pumpPos(tester);
    await tester.tap(find.text('Alpha Tablets'));
    await settle(tester);
    expect(find.text('Cart (1)'), findsOneWidget);
    // Grid cell + cart line both show the medicine name.
    expect(find.text('Alpha Tablets'), findsNWidgets(2));

    await tester.tap(find.byTooltip('Increase quantity'));
    await settle(tester);
    expect(find.text('2'), findsOneWidget);

    await tester.tap(find.byTooltip('Decrease quantity'));
    await settle(tester);
    expect(find.text('1'), findsOneWidget);

    // Decreasing at quantity 1 removes the line (pre-C-5.2
    // _updateQuantity behaviour, unchanged).
    await tester.tap(find.byTooltip('Decrease quantity'));
    await settle(tester);
    expect(find.text('Cart (0)'), findsOneWidget);
    expect(find.text('Alpha Tablets'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('discount row shows at zero and the change bar is live', (
    tester,
  ) async {
    await pumpPos(tester);
    await tester.tap(find.text('Alpha Tablets'));
    await settle(tester);

    // The discount row is rendered even when the discount is 0,
    // and with an empty paid field the change due is 0 (checkout's
    // own "paid in full" fallback): both show the zero amount.
    expect(find.text('Discount:'), findsOneWidget);
    expect(find.text(AppFormatters.currency(0)), findsNWidgets(2));
    expect(find.text('Change:'), findsOneWidget);

    // Typing a paid amount above the 100.00 total updates the
    // change bar immediately (no checkout involved). The finder is
    // scoped to the change bar: Beta's grid price is also 50.00.
    await tester.enterText(find.byType(TextField).at(1), '150');
    await settle(tester);
    final changeBar = find.ancestor(
      of: find.text('Change:'),
      matching: find.byType(Container),
    );
    expect(
      find.descendant(
        of: changeBar,
        matching: find.text(AppFormatters.currency(50)),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('pay button carries no invented shortcut labels', (tester) async {
    await pumpPos(tester);
    expect(find.text('PAY NOW'), findsOneWidget);
    expect(find.textContaining('(F5)'), findsNothing);
    expect(find.textContaining('(F2)'), findsNothing);
    await disposePage(tester);
  });
}

/// An [AuthNotifier] pinned to a fixed signed-in state (same
/// pattern as the E8 harness).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}
