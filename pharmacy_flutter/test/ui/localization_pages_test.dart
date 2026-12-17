import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/storage_values.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/inventory/inventory_page.dart';
import 'package:pharmacy_flutter/ui/prescriptions/prescriptions_page.dart';
import 'package:pharmacy_flutter/ui/purchases/purchases_page.dart';

/// Phase E6 (findings E-3/E-4/E-5): the Prescriptions, Purchases, and
/// Inventory pages render through the localization maps in BOTH
/// locales — dialog titles, field labels, validators, list headers,
/// and empty states — with no hardcoded chrome left.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-e6';
  const categoryId = 'cat-e6';
  const medicineId = 'med-e6';

  late AppDatabase db;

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
            name: drift.Value('E6 Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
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
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: const drift.Value(medicineId),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: const drift.Value(categoryId),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            reorderLevel: drift.Value(
              ScaledValueConverter.quantityToStorage(5),
            ),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(100),
            ),
          ),
        );
    await db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: const drift.Value('batch-e6'),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: const drift.Value(medicineId),
            batchNumber: const drift.Value('B-E6'),
            expiryDate: drift.Value(
              dateToExpiryString(
                DateTime.now().add(const Duration(days: 90)),
              ),
            ),
            purchasePrice: drift.Value(
              ScaledValueConverter.moneyToStorage(70),
            ),
            receivedQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(100),
            ),
            currentQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(100),
            ),
          ),
        );
    await db
        .into(db.patients)
        .insert(
          const PatientsCompanion(
            id: drift.Value('pat-e6'),
            pharmacyId: drift.Value(pharmacyId),
            patientNumber: drift.Value('P-0001'),
            firstName: drift.Value('Budi'),
            lastName: drift.Value('Santoso'),
          ),
        );
    await db
        .into(db.prescriptions)
        .insert(
          PrescriptionsCompanion(
            id: const drift.Value('rx-e6'),
            pharmacyId: const drift.Value(pharmacyId),
            patientId: const drift.Value('pat-e6'),
            createdById: const drift.Value('user-admin'),
            prescriptionNumber: const drift.Value('RX-001'),
            prescriberName: const drift.Value('dr. Ani'),
            prescriptionDate: drift.Value(
              DateTime.now().millisecondsSinceEpoch,
            ),
          ),
        );
    await db
        .into(db.prescriptionItems)
        .insert(
          PrescriptionItemsCompanion(
            id: const drift.Value('rxi-e6'),
            prescriptionId: const drift.Value('rx-e6'),
            medicineId: const drift.Value(medicineId),
            quantityPrescribed: drift.Value(
              ScaledValueConverter.quantityToStorage(10),
            ),
            directions: const drift.Value('3x1 after meals'),
          ),
        );
    await db
        .into(db.suppliers)
        .insert(
          const SuppliersCompanion(
            id: drift.Value('sup-e6'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('PT Sumber'),
          ),
        );
    await db
        .into(db.purchases)
        .insert(
          PurchasesCompanion(
            id: const drift.Value('po-e6'),
            pharmacyId: const drift.Value(pharmacyId),
            supplierId: const drift.Value('sup-e6'),
            createdById: const drift.Value('user-admin'),
            purchaseNumber: const drift.Value('PO-001'),
            status: const drift.Value(PurchaseStatus.ordered),
            purchaseDate: drift.Value(DateTime.now().millisecondsSinceEpoch),
            totalAmount: drift.Value(
              ScaledValueConverter.moneyToStorage(250),
            ),
          ),
        );
    await db
        .into(db.purchaseItems)
        .insert(
          PurchaseItemsCompanion(
            id: const drift.Value('poi-e6'),
            purchaseId: const drift.Value('po-e6'),
            medicineId: const drift.Value(medicineId),
            orderedQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(5),
            ),
            unitCost: drift.Value(ScaledValueConverter.moneyToStorage(50)),
            totalCost: drift.Value(ScaledValueConverter.moneyToStorage(250)),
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
    required Widget home,
  }) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    final user = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();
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
        child: MaterialApp(
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: home,
        ),
      ),
    );
    await settle(tester);
  }

  // -------------------------------------------------------------------
  // Prescriptions
  // -------------------------------------------------------------------

  testWidgets('prescriptions chrome in English, incl. dialogs', (
    tester,
  ) async {
    await pumpPage(
      tester,
      locale: const Locale('en'),
      home: const PrescriptionsPage(),
    );
    expect(find.text('Prescription No.'), findsOneWidget);
    expect(find.text('Action'), findsOneWidget);
    expect(find.text('RX-001'), findsOneWidget);

    // Create dialog + validator.
    await tester.tap(find.text('New Prescription'));
    await settle(tester);
    expect(find.text('Record Prescription'), findsOneWidget);
    expect(find.text('Patient *'), findsOneWidget);
    expect(find.text('Prescriber Doctor *'), findsOneWidget);
    expect(find.text('Directions / Dosage Signa'), findsOneWidget);
    expect(find.text('Save Prescription'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Prescriber Doctor *'),
      '',
    );
    await tester.tap(find.text('Save Prescription'));
    await settle(tester);
    expect(find.text('Required'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);

    // Dispense dialog.
    // C-5.6 disclosed change: the row actions are icon buttons now;
    // the tap goes through the button's tooltip (same label text).
    await tester.tap(find.byTooltip('Dispensing'));
    await settle(tester);
    expect(find.text('Dispense Prescription: RX-001'), findsOneWidget);
    expect(find.textContaining('Patient:'), findsOneWidget);
    expect(find.textContaining('Doctor:'), findsOneWidget);
    expect(find.text('Medicines to be dispensed:'), findsOneWidget);
    expect(find.textContaining('Total Cost:'), findsOneWidget);
    expect(find.text('Process Dispensing & Pay'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('prescriptions chrome in Arabic, incl. dialogs', (
    tester,
  ) async {
    await pumpPage(
      tester,
      locale: const Locale('ar'),
      home: const PrescriptionsPage(),
    );
    expect(find.text('رقم الوصفة'), findsOneWidget);
    expect(find.text('إجراء'), findsOneWidget);

    await tester.tap(find.text('تسجيل وصفة طبية'));
    await settle(tester);
    expect(find.text('اسم الطبيب المعالج *'), findsOneWidget);
    expect(find.text('حفظ الوصفة الطبية'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'اسم الطبيب المعالج *'),
      '',
    );
    await tester.tap(find.text('حفظ الوصفة الطبية'));
    await settle(tester);
    expect(find.text('حقل مطلوب'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await settle(tester);

    // C-5.6 disclosed change: icon-button row action, tapped via
    // its tooltip (same label text).
    await tester.tap(find.byTooltip('صرف الدواء'));
    await settle(tester);
    expect(find.text('صرف الوصفة الطبية: RX-001'), findsOneWidget);
    expect(find.textContaining('المريض:'), findsOneWidget);
    expect(find.textContaining('الطبيب:'), findsOneWidget);
    expect(find.text('الأدوية الموصوفة المراد صرفها:'), findsOneWidget);
    expect(find.textContaining('التكلفة الإجمالية:'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Purchases
  // -------------------------------------------------------------------

  testWidgets('purchases chrome in English, incl. receive + cancel', (
    tester,
  ) async {
    await pumpPage(
      tester,
      locale: const Locale('en'),
      home: const PurchasesPage(),
    );
    expect(find.text('PO No.'), findsOneWidget);
    expect(find.text('PO-001'), findsOneWidget);

    // C-5.5 disclosed change: the row actions are icon buttons now;
    // the tap goes through the button's tooltip (same label text).
    await tester.tap(find.byTooltip('Receive Goods'));
    await settle(tester);
    expect(
      find.text('Delivery Note / Supplier Invoice No. *'),
      findsOneWidget,
    );
    expect(find.text('Incoming Items & Batch Numbers:'), findsOneWidget);
    expect(find.textContaining('Ordered Qty:'), findsOneWidget);
    expect(find.text('Batch No. *'), findsOneWidget);
    expect(find.text('Save & Add to Stock'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);

    // C-5.5 disclosed change: icon button — tap via its tooltip.
    await tester.tap(find.byTooltip('Cancel Purchase Order'));
    await settle(tester);
    expect(find.text('Cancel Purchase Order'), findsWidgets);
    expect(find.text('Cancellation Reason *'), findsOneWidget);
    expect(find.text('Confirm Cancellation'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('purchases chrome in Arabic, incl. receive dialog', (
    tester,
  ) async {
    await pumpPage(
      tester,
      locale: const Locale('ar'),
      home: const PurchasesPage(),
    );
    expect(find.text('رقم أمر الشراء'), findsOneWidget);
    expect(find.text('PO-001'), findsOneWidget);

    // C-5.5 disclosed change: icon button — tap via its tooltip.
    await tester.tap(find.byTooltip('استلام الشحنة'));
    await settle(tester);
    expect(find.text('رقم إشعار الاستلام / فاتورة المورد *'), findsOneWidget);
    expect(find.text('الأصناف الواردة وأرقام التشغيلات:'), findsOneWidget);
    expect(find.text('حفظ وإضافة للمخزون'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Inventory
  // -------------------------------------------------------------------

  testWidgets('inventory Arabic: batches, adjust dialog, empty state', (
    tester,
  ) async {
    await pumpPage(
      tester,
      locale: const Locale('ar'),
      home: const InventoryPage(),
    );
    expect(find.text('قائمة التشغيلات والمخزون'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(ExpansionTile),
        matching: find.text('Paracetamol 500mg'),
      ),
    );
    await settle(tester);
    expect(find.textContaining('رقم التشغيلة'), findsWidgets);
    expect(find.textContaining('تاريخ الصلاحية'), findsWidgets);
    expect(find.textContaining('سعر الشراء'), findsWidgets);

    await tester.ensureVisible(find.byTooltip('تسوية المخزون (جرد)'));
    await settle(tester);
    await tester.tap(find.byTooltip('تسوية المخزون (جرد)'));
    await settle(tester);
    expect(find.textContaining('تسوية المخزون (جرد)'), findsWidgets);
    expect(find.textContaining('المخزون الحالي'), findsOneWidget);
    expect(find.text('حفظ التعديل'), findsOneWidget);
    expect(find.text('إلغاء'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await settle(tester);

    await tester.tap(find.text('ينتهي قريبًا (أقل من 60 يوم)'));
    await settle(tester);
    expect(
      find.text('ممتاز! لا توجد أدوية تنتهي صلاحيتها قريباً.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('inventory English regression: expiring empty state', (
    tester,
  ) async {
    await pumpPage(
      tester,
      locale: const Locale('en'),
      home: const InventoryPage(),
    );
    await tester.tap(find.text('Expiring Soon (<60 days)'));
    await settle(tester);
    expect(
      find.text('All clear! No medicines expiring soon.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
