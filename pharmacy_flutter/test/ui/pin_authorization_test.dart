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

import '../support/sales_pin_test_helper.dart';

/// Feature D at the POS: the shared PIN authorization dialog gates
/// checkout. A wrong PIN keeps the dialog open with the sale
/// un-created; cancelling creates nothing; the correct PIN
/// completes the sale attributed to the PIN owner.
void main() {
  const pharmacyId = 'ph-pin-ui';
  const categoryId = 'cat-pin-ui';
  const userId = 'user-pharm';

  late AppDatabase db;
  late Pharmacy pharmacy;
  late User user;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('PIN Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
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
            id: drift.Value('role-pharm'),
            name: drift.Value(RoleName.pharmacist),
          ),
        );
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value(userId),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-pharm'),
            name: drift.Value('Pharmacist'),
            username: drift.Value('pharmacist'),
            passwordHash: drift.Value('hash'),
          ),
        );
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: const drift.Value('med-pin'),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: const drift.Value(categoryId),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(100)),
            reorderLevel: drift.Value(
              ScaledValueConverter.quantityToStorage(1),
            ),
          ),
        );
    await db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: const drift.Value('batch-pin'),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: const drift.Value('med-pin'),
            batchNumber: const drift.Value('PIN-001'),
            expiryDate: drift.Value(
              PharmacyTime.expiryDatePlusDays(
                PharmacyTime.todayExpiryString(),
                365,
              ),
            ),
            purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(70)),
            receivedQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(10),
            ),
            currentQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(10),
            ),
          ),
        );
    pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    user = await (db.select(
      db.users,
    )..where((t) => t.id.equals(userId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
    await SalesPinTestHelper.setPin(db, userId);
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

  Future<void> openCheckoutWithItem(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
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
          home: SalesPage(),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('Paracetamol 500mg'));
    await settle(tester);
    await tester.tap(find.text('PAY NOW'));
    await settle(tester);
    expect(find.byKey(const Key('pinAuthorizationField')), findsOneWidget);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('wrong PIN keeps the dialog open and creates no sale; '
      'the correct PIN then completes it', (tester) async {
    await openCheckoutWithItem(tester);

    await tester.enterText(
      find.byKey(const Key('pinAuthorizationField')),
      SalesPinTestHelper.unmatchedPin,
    );
    await tester.tap(find.byKey(const Key('pinAuthorizationConfirm')));
    await settle(tester);

    // Still in the dialog, no success, nothing sold.
    expect(find.byKey(const Key('pinAuthorizationField')), findsOneWidget);
    expect(find.text('Transaction Successful!'), findsNothing);
    expect(await db.select(db.sales).get(), isEmpty);

    await tester.enterText(
      find.byKey(const Key('pinAuthorizationField')),
      SalesPinTestHelper.defaultPin,
    );
    await tester.tap(find.byKey(const Key('pinAuthorizationConfirm')));
    await settle(tester);

    expect(find.text('Transaction Successful!'), findsOneWidget);
    final sales = await db.select(db.sales).get();
    expect(sales, hasLength(1));
    expect(sales.single.soldById, userId);
    await disposePage(tester);
  });

  testWidgets('cancelling the PIN dialog aborts checkout with no '
      'sale and no stock movement', (tester) async {
    await openCheckoutWithItem(tester);

    await tester.tap(find.text('Cancel'));
    await settle(tester);

    expect(find.byKey(const Key('pinAuthorizationField')), findsNothing);
    expect(find.text('Transaction Successful!'), findsNothing);
    expect(await db.select(db.sales).get(), isEmpty);
    final batch = await (db.select(
      db.batches,
    )..where((t) => t.id.equals('batch-pin'))).getSingle();
    expect(ScaledValueConverter.storageToQuantity(batch.currentQuantity), 10.0);
    await disposePage(tester);
  });
}

class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super.ref, AuthState fixedState) {
    state = fixedState;
  }
}
