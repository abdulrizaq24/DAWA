import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/formatters.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';
import 'package:pharmacy_flutter/ui/reports/reports_page.dart';

import '../support/sales_pin_test_helper.dart';

/// C-8 (Feature 3): bank transfer reference visibility on the
/// Reports page. Sales are built through the real [SaleService]
/// (PIN-authorized, C-6) so the reference travels the genuine chain
/// — POS input → `payments.transaction_reference` → the reports
/// read — and the page is pumped with the reports_c59 harness
/// pattern (real in-memory database behind the page's providers).
///
/// Presentation contract under test:
/// * the transactions table shows the payment METHOD only, with a
///   'REF: …' second line under it — only for a bank transfer that
///   recorded a reference;
/// * tapping a transaction row opens the invoice details dialog:
///   a 'Transfer Reference Code: …' row appears ONLY under a bank
///   transfer payment carrying a reference — never for cash, never
///   for a transfer without one.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late Directory docsDir;
  late SaleService saleService;
  late Pharmacy pharmacy;
  late User admin;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    docsDir = await Directory.systemTemp.createTemp('c8-invoice-docs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async {
            if (call.method == 'getApplicationDocumentsDirectory') {
              return docsDir.path;
            }
            return null;
          },
        );

    final authDao = AuthDao(db);
    saleService = SaleService(db, SaleDao(db), BatchDao(db), InventoryDao(db));

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Invoice Pharmacy'),
        timezone: const drift.Value('Africa/Khartoum'),
      ),
    );
    pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
    final adminRole = await authDao.insertRole(
      RolesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        name: const drift.Value(RoleName.admin),
      ),
    );
    final pharmacistRole = await authDao.insertRole(
      RolesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        name: const drift.Value(RoleName.pharmacist),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(adminId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(adminRole.id),
        name: const drift.Value('Admin'),
        username: const drift.Value('admin'),
        passwordHash: const drift.Value('hash'),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(pharmacistId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(pharmacistRole.id),
        name: const drift.Value('Pharmacist'),
        username: const drift.Value('pharmacist'),
        passwordHash: const drift.Value('hash'),
      ),
    );
    admin = await (db.select(
      db.users,
    )..where((t) => t.id.equals(adminId))).getSingle();
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('General'),
          ),
        );
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(medicineId),
            pharmacyId: drift.Value(pharmacyId),
            categoryId: drift.Value(categoryId),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(100)),
          ),
        );
    await BatchDao(db).insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: const drift.Value('C8-001'),
        expiryDate: drift.Value(
          PharmacyTime.expiryDatePlusDays(
            PharmacyTime.todayExpiryString(),
            365,
          ),
        ),
        purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(70)),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(100),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(100),
        ),
      ),
    );
    await SalesPinTestHelper.setPin(db, pharmacistId);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    PharmacyRuntimeConfig.reset();
    await db.close();
    await docsDir.delete(recursive: true);
  });

  Future<SaleWithDetails> sell({
    required PaymentMethod method,
    String? reference,
  }) async {
    final result = await saleService.createSale(
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      items: [
        SaleCartItemInput(
          medicineId: medicineId,
          medicineName: 'Paracetamol 500mg',
          quantity: 1,
          unitPrice: 100,
        ),
      ],
      payment: SalePaymentInput(
        method: method,
        amount: 100,
        transactionReference: reference,
      ),
    );
    final details = await SaleDao(db).getById(result.sale.id);
    expect(details, isNotNull);
    return details!;
  }

  Widget app() {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        authStateProvider.overrideWith(
          (ref) => FixedAuthNotifier(
            ref,
            AuthState(currentUser: admin, currentPharmacy: pharmacy),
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
        home: ReportsPage(),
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

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app());
    await settle(tester);
  }

  Future<void> openInvoice(WidgetTester tester, String invoiceNumber) async {
    final row = find.text(invoiceNumber);
    expect(row, findsOneWidget);
    await tester.ensureVisible(row);
    await settle(tester);
    await tester.tap(row);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
  }

  Finder inDialog(Finder matching) =>
      find.descendant(of: find.byType(AlertDialog), matching: matching);

  testWidgets(
    'bank transfer WITH reference: REF line in the table, reference '
    'row in the invoice dialog',
    (tester) async {
      final sale = await sell(
        method: PaymentMethod.bankTransfer,
        reference: 'TRX-847219',
      );
      // The persisted chain the page renders from.
      expect(sale.payments.single.transactionReference, 'TRX-847219');

      await pumpPage(tester);

      // Table: method on its own line, reference beneath it; the old
      // C-7 parenthetical format is gone.
      expect(find.text('REF: TRX-847219'), findsOneWidget);
      expect(find.text('Bank Transfer'), findsWidgets);
      expect(find.text('Bank Transfer (TRX-847219)'), findsNothing);
      expect(tester.takeException(), isNull);

      await openInvoice(tester, sale.sale.invoiceNumber);
      expect(inDialog(find.text('Invoice Details')), findsOneWidget);
      expect(
        inDialog(find.textContaining(sale.sale.invoiceNumber)),
        findsOneWidget,
      );
      expect(inDialog(find.text('Paracetamol 500mg')), findsOneWidget);
      expect(
        inDialog(find.text('Payment Method: Bank Transfer')),
        findsOneWidget,
      );
      expect(
        inDialog(find.text('Transfer Reference Code: TRX-847219')),
        findsOneWidget,
      );
      expect(
        inDialog(find.text('Total: ${AppFormatters.currency(100)}')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(inDialog(find.text('Close')));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'cash sale: no REF text anywhere, dialog has no reference row',
    (tester) async {
      final sale = await sell(method: PaymentMethod.cash);
      expect(sale.payments.single.transactionReference, isNull);

      await pumpPage(tester);

      expect(find.textContaining('REF:'), findsNothing);
      expect(tester.takeException(), isNull);

      await openInvoice(tester, sale.sale.invoiceNumber);
      expect(
        inDialog(find.text('Payment Method: Cash')),
        findsOneWidget,
      );
      expect(
        inDialog(find.textContaining('Transfer Reference')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'bank transfer WITHOUT a reference: method only, in table and '
    'dialog alike',
    (tester) async {
      final sale = await sell(method: PaymentMethod.bankTransfer);
      expect(sale.payments.single.transactionReference, isNull);

      await pumpPage(tester);

      expect(find.text('Bank Transfer'), findsWidgets);
      expect(find.textContaining('REF:'), findsNothing);
      expect(tester.takeException(), isNull);

      await openInvoice(tester, sale.sale.invoiceNumber);
      expect(
        inDialog(find.text('Payment Method: Bank Transfer')),
        findsOneWidget,
      );
      expect(
        inDialog(find.textContaining('Transfer Reference')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}
