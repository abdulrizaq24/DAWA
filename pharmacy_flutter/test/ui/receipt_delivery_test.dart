import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/export_service.dart';
import 'package:pharmacy_flutter/ui/sales/sales_page.dart';
import '../support/sales_pin_test_helper.dart';

/// Phase E7 delivery coverage (finding B-6): the POS Print Receipt
/// action must DELIVER the generated PDF through saveExportFile —
/// success is shown only after a real file exists — and a generation
/// failure must surface the localized error with NO success message
/// and NO file. (The web download path cannot run in widget tests;
/// it shares the same saveExportFile call and is covered by the
/// Reports export path elsewhere.)
void main() {
  const pharmacyId = 'ph-e7-pos';
  const categoryId = 'cat-e7-pos';

  late AppDatabase db;
  late Directory docsDir;
  late Pharmacy pharmacy;
  late User user;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    docsDir = await Directory.systemTemp.createTemp('e7-pos-docs');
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

    await db.into(db.pharmacies).insert(
      const PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: drift.Value('POS Pharmacy'),
        timezone: drift.Value('Africa/Khartoum'),
      ),
    );
    await db.into(db.categories).insert(
      const CategoriesCompanion(
        id: drift.Value(categoryId),
        pharmacyId: drift.Value(pharmacyId),
        name: drift.Value('General'),
      ),
    );
    await db.into(db.roles).insert(
      const RolesCompanion(
        id: drift.Value('role-pharm'),
        name: drift.Value(RoleName.pharmacist),
      ),
    );
    await db.into(db.users).insert(
      const UsersCompanion(
        id: drift.Value('user-pharm'),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value('role-pharm'),
        name: drift.Value('Pharmacist'),
        username: drift.Value('pharmacist'),
        passwordHash: drift.Value('hash'),
      ),
    );
    await db.into(db.medicines).insert(
      MedicinesCompanion(
        id: const drift.Value('med-pos'),
        pharmacyId: const drift.Value(pharmacyId),
        categoryId: const drift.Value(categoryId),
        name: const drift.Value('Paracetamol 500mg'),
        dosageForm: const drift.Value('Tablet'),
        baseUnit: const drift.Value('Strip'),
        sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(100)),
        reorderLevel: drift.Value(ScaledValueConverter.quantityToStorage(1)),
      ),
    );
    await db.into(db.batches).insert(
      BatchesCompanion(
        id: const drift.Value('batch-pos'),
        pharmacyId: const drift.Value(pharmacyId),
        medicineId: const drift.Value('med-pos'),
        batchNumber: const drift.Value('POS-001'),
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
    )..where((t) => t.id.equals('user-pharm'))).getSingle();

    // Feature D: the session user authorizes checkout with a PIN.
    await SalesPinTestHelper.setPin(db, 'user-pharm');
    PharmacyRuntimeConfig.apply(pharmacy);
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

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> checkoutToSuccessDialog(
    WidgetTester tester, {
    required List<Override> extraOverrides,
  }) async {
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
          ...extraOverrides,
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
    // Feature D: the PIN authorization dialog gates the sale.
    await tester.enterText(
      find.byKey(const Key('pinAuthorizationField')),
      SalesPinTestHelper.defaultPin,
    );
    await tester.tap(find.byKey(const Key('pinAuthorizationConfirm')));
    await settle(tester);
    expect(find.text('Transaction Successful!'), findsOneWidget);
    expect(find.text('Print Receipt'), findsOneWidget);
  }

  List<File> receiptFiles() => docsDir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.contains('receipt-') && f.path.endsWith('.pdf'))
      .toList();

  /// Ends a test without tripping the fake-async invariants: the
  /// SnackBar auto-dismiss timer and the drift stream-cancel timers
  /// must fire in fake time BEFORE the tree is disposed — disposing
  /// first deadlocks pumpWidget against those pending timers (the
  /// E3/E4 harness quirk, in its sharpest form on this page).
  Future<void> disposePage(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('print receipt delivers a real PDF file, then reports success',
      (tester) async {
    await checkoutToSuccessDialog(tester, extraOverrides: const []);
    await tester.tap(find.text('Print Receipt'));
    await settle(tester);

    // A real file landed in the documents directory, and it is the
    // generated PDF (magic bytes), not an empty placeholder.
    final files = receiptFiles();
    expect(files, hasLength(1));
    final bytes = files.single.readAsBytesSync();
    expect(bytes.length, greaterThan(1000));
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    // Success is reported only now that delivery returned — the
    // message names the saved file (the B-6 contract).
    expect(find.textContaining('Receipt saved to:'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  }, timeout: const Timeout(Duration(seconds: 45)));

  testWidgets('generation failure: localized error, NO success, NO file',
      (tester) async {
    final throwing = ThrowingExportService(
      AuthorizationService(AuthDao(db)),
    );
    await checkoutToSuccessDialog(
      tester,
      extraOverrides: [exportServiceProvider.overrideWithValue(throwing)],
    );
    await tester.tap(find.text('Print Receipt'));
    await settle(tester);

    // The E6 localized fallback is shown; success is never claimed
    // and nothing was delivered.
    expect(
      find.text('Operation failed. Please try again.'),
      findsOneWidget,
    );
    expect(find.textContaining('Receipt saved to:'), findsNothing);
    expect(receiptFiles(), isEmpty);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  }, timeout: const Timeout(Duration(seconds: 45)));

}

class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

/// An [ExportService] whose receipt generation always fails, to
/// prove the POS handler cannot claim success without delivery.
class ThrowingExportService extends ExportService {
  ThrowingExportService(super.authz);

  @override
  Future<Uint8List> generateReceiptPdf(
    SaleWithDetails sale,
    String pharmacyName, {
    required String requestedById,
    required AppLocalizations loc,
  }) async {
    throw StateError('simulated generation failure');
  }
}
