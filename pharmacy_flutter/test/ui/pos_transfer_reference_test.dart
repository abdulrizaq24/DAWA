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

/// C-7 (Feature 3) at the POS: the customer's optional bank-transfer
/// reference lives in the payment section (never in the staff PIN
/// dialog). It appears only for Bank Transfer, is trimmed before it
/// is stored on the payment row, and an empty reference completes
/// the sale with a null reference.
void main() {
  const pharmacyId = 'ph-trx-ui';
  const categoryId = 'cat-trx-ui';
  const userId = 'user-trx';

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
            name: drift.Value('Transfer Pharmacy'),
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
            id: drift.Value('role-trx'),
            name: drift.Value(RoleName.pharmacist),
          ),
        );
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value(userId),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-trx'),
            name: drift.Value('Pharmacist'),
            username: drift.Value('pharmacist'),
            passwordHash: drift.Value('hash'),
          ),
        );
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: const drift.Value('med-trx'),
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
            id: const drift.Value('batch-trx'),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: const drift.Value('med-trx'),
            batchNumber: const drift.Value('TRX-001'),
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

  Future<void> openPosWithItem(WidgetTester tester) async {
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
  }

  Future<void> selectPaymentMethod(WidgetTester tester, String label) async {
    final dropdown = find.byWidgetPredicate(
      (w) => w is DropdownButtonFormField<PaymentMethod>,
    );
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await settle(tester);
    await tester.tap(find.text(label).last);
    await settle(tester);
  }

  Future<void> checkoutWithPin(WidgetTester tester) async {
    await tester.tap(find.text('PAY NOW'));
    await settle(tester);
    expect(find.byKey(const Key('pinAuthorizationField')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('pinAuthorizationField')),
      SalesPinTestHelper.defaultPin,
    );
    await tester.tap(find.byKey(const Key('pinAuthorizationConfirm')));
    await settle(tester);
    expect(find.text('Transaction Successful!'), findsOneWidget);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  final referenceField = find.byKey(const Key('transferReferenceField'));

  testWidgets('the reference field appears only for Bank Transfer, '
      'with the exact label and hint', (tester) async {
    await openPosWithItem(tester);

    // Default method is Cash: no reference field.
    expect(referenceField, findsNothing);

    await selectPaymentMethod(tester, 'Bank Transfer');
    expect(referenceField, findsOneWidget);
    expect(find.text('Transfer Reference Code (Optional)'), findsOneWidget);
    expect(find.text('Enter transfer ref code from buyer'), findsOneWidget);

    // Switching back to Cash hides it again.
    await selectPaymentMethod(tester, 'Cash');
    expect(referenceField, findsNothing);
    await disposePage(tester);
  });

  testWidgets('a padded reference is stored TRIMMED on the payment '
      'row after a PIN-authorized checkout', (tester) async {
    await openPosWithItem(tester);
    await selectPaymentMethod(tester, 'Bank Transfer');

    await tester.ensureVisible(referenceField);
    await tester.enterText(referenceField, '  TRX-12345  ');
    await settle(tester);

    await checkoutWithPin(tester);

    final payments = await db.select(db.payments).get();
    expect(payments, hasLength(1));
    expect(payments.single.paymentMethod, PaymentMethod.bankTransfer);
    expect(payments.single.transactionReference, 'TRX-12345');
    await disposePage(tester);
  });

  testWidgets('bank transfer with an EMPTY reference completes and '
      'stores null', (tester) async {
    await openPosWithItem(tester);
    await selectPaymentMethod(tester, 'Bank Transfer');
    expect(referenceField, findsOneWidget);

    await checkoutWithPin(tester);

    final payments = await db.select(db.payments).get();
    expect(payments, hasLength(1));
    expect(payments.single.paymentMethod, PaymentMethod.bankTransfer);
    expect(payments.single.transactionReference, isNull);
    await disposePage(tester);
  });
}

class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super.ref, AuthState fixedState) {
    state = fixedState;
  }
}
