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
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/ui/inventory/inventory_page.dart';
import 'package:pharmacy_flutter/ui/shared/status_presentation.dart';

/// Phase E3 widget coverage: the expired view, the low-stock view,
/// the usable/total split on the batches tab, and the expired-batch
/// warning in the stock-adjustment dialog (findings C-2, C-3, C-9,
/// C-10).
///
/// The page is pumped directly against a seeded in-memory database;
/// the real AuthNotifier picks the seeded pharmacy up from
/// `databaseProvider`, exactly as in production. Expiry strings are
/// seeded relative to the PHARMACY calendar (the seeded pharmacy is
/// Africa/Khartoum, applied to PharmacyRuntimeConfig up front).
void main() {
  const pharmacyId = 'ph-ui';
  const categoryId = 'cat-ui';

  late AppDatabase db;

  String plusDays(int days) =>
      PharmacyTime.expiryDatePlusDays(PharmacyTime.todayExpiryString(), days);

  Future<void> addMedicine({
    required String id,
    required String name,
    required double reorderLevel,
  }) {
    return db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: const drift.Value(categoryId),
            name: drift.Value(name),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(100),
            ),
            reorderLevel: drift.Value(
              ScaledValueConverter.quantityToStorage(reorderLevel),
            ),
          ),
        );
  }

  Future<void> addBatch({
    required String medicineId,
    required String batchNumber,
    required double quantity,
    required String expiryDate,
  }) {
    return db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: drift.Value('batch-$batchNumber'),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: drift.Value(medicineId),
            batchNumber: drift.Value(batchNumber),
            expiryDate: drift.Value(expiryDate),
            purchasePrice: drift.Value(
              ScaledValueConverter.moneyToStorage(70),
            ),
            receivedQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(quantity),
            ),
            currentQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(quantity),
            ),
          ),
        );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('UI Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);

    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );

    // A: only an expired batch.
    await addMedicine(id: 'med-a', name: 'Amoxicillin 500mg', reorderLevel: 5);
    await addBatch(
      medicineId: 'med-a',
      batchNumber: 'EXP-001',
      quantity: 7,
      expiryDate: plusDays(-1),
    );
    // B: healthy stock below its reorder level (low stock).
    await addMedicine(
      id: 'med-b',
      name: 'Paracetamol 500mg',
      reorderLevel: 10,
    );
    await addBatch(
      medicineId: 'med-b',
      batchNumber: 'OK-001',
      quantity: 3,
      expiryDate: plusDays(365),
    );
    // C: mixed expired + usable stock.
    await addMedicine(id: 'med-c', name: 'Ibuprofen 200mg', reorderLevel: 1);
    await addBatch(
      medicineId: 'med-c',
      batchNumber: 'EXP-002',
      quantity: 7,
      expiryDate: plusDays(-1),
    );
    await addBatch(
      medicineId: 'med-c',
      batchNumber: 'OK-002',
      quantity: 5,
      expiryDate: plusDays(365),
    );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  /// Pumps the inventory page on [tab] and lets the in-memory
  /// database's isolate round-trips and the auth bootstrap settle.
  Future<void> pumpPage(WidgetTester tester, InventoryTab tab) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: InventoryPage(initialTab: tab),
        ),
      ),
    );
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  /// Unmounts the page and flushes drift's stream-query cleanup.
  ///
  /// Cancelling a drift `.watch()` subscription (the batches tab's
  /// medicines stream) makes StreamQueryStore.markAsClosed schedule
  /// a zero-duration Timer; the test binding's invariant check runs
  /// as soon as the test body ends and would flag that timer as
  /// still pending. Pumping an empty tree plus one short frame
  /// first lets the cleanup timer fire inside the test body.
  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('expired tab lists expired batches with medicine names', (
    tester,
  ) async {
    await pumpPage(tester, InventoryTab.expired);

    expect(find.text('Amoxicillin 500mg'), findsWidgets);
    expect(find.textContaining('EXP-001'), findsWidgets);
    expect(find.text('Ibuprofen 200mg'), findsWidgets);
    expect(find.textContaining('EXP-002'), findsWidgets);
    // The healthy batch must not leak into the expired view.
    expect(find.textContaining('OK-001'), findsNothing);
    await disposePage(tester);
  });

  testWidgets('low stock tab shows usable stock against reorder level', (
    tester,
  ) async {
    await pumpPage(tester, InventoryTab.lowStock);

    expect(find.text('Paracetamol 500mg'), findsWidgets);
    expect(find.textContaining('Usable Stock: 3'), findsWidgets);
    expect(find.textContaining('Reorder Level: 10'), findsWidgets);
    await disposePage(tester);
  });

  testWidgets(
    'batches tab header separates usable, total and expired stock',
    (tester) async {
      await pumpPage(tester, InventoryTab.batches);

      // Medicine C: 5 usable + 7 expired = 12 physical.
      expect(find.textContaining('Usable Stock: 5'), findsWidgets);
      expect(find.textContaining('Total Stock: 12'), findsWidgets);
      expect(find.textContaining('Expired Stock: 7'), findsWidgets);
      await disposePage(tester);
    },
  );

  testWidgets(
    'adjust dialog warns for an expired batch and not for a healthy one',
    (tester) async {
      await pumpPage(tester, InventoryTab.batches);

      const warningText =
          'This batch is expired. Increasing its quantity will not '
          'make the stock usable or sellable.';

      // Expired batch (medicine A): expand and open the adjust dialog.
      await tester.tap(find.text('Amoxicillin 500mg'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.byIcon(Icons.edit_note).first);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(warningText), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(AlertDialog), findsNothing);

      // Healthy batch (medicine B): the dialog carries no warning.
      await tester.tap(find.text('Paracetamol 500mg'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.byIcon(Icons.edit_note).last);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(warningText), findsNothing);

      await tester.tap(find.text('Cancel'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await disposePage(tester);
    },
  );

  group('batchExpiryPresentation labels and tones (EN + AR)', () {
    // Fixed pharmacy day: Jan 1, 2026 in America/New_York.
    final at = DateTime.utc(2026, 1, 2, 4, 30);
    final en = AppLocalizations(const Locale('en'));
    final ar = AppLocalizations(const Locale('ar'));

    setUp(() async {
      final cfgDb = AppDatabase(NativeDatabase.memory());
      await cfgDb
          .into(cfgDb.pharmacies)
          .insert(
            const PharmaciesCompanion(
              id: drift.Value('ph-badge'),
              name: drift.Value('Badge Pharmacy'),
              timezone: drift.Value('America/New_York'),
            ),
          );
      final row = await (cfgDb.select(
        cfgDb.pharmacies,
      )..where((t) => t.id.equals('ph-badge'))).getSingle();
      PharmacyRuntimeConfig.apply(row);
      await cfgDb.close();
    });

    test('expired -> error tone, localized in both languages', () {
      final pEn = batchExpiryPresentation('2025-12-31', en, at: at);
      expect(pEn.label, 'Expired');
      expect(pEn.tone, StatusBadgeTone.error);
      expect(batchExpiryPresentation('2025-12-31', ar, at: at).label, 'منتهية الصلاحية');
    });

    test('expiring soon -> warning tone, localized in both languages', () {
      final pEn = batchExpiryPresentation('2026-01-01', en, at: at);
      expect(pEn.label, 'Expiring soon');
      expect(pEn.tone, StatusBadgeTone.warning);
      expect(batchExpiryPresentation('2026-01-01', ar, at: at).label, 'تنتهي قريبًا');
    });

    test('healthy -> success tone, localized in both languages', () {
      final pEn = batchExpiryPresentation('2027-06-01', en, at: at);
      expect(pEn.label, 'Usable');
      expect(pEn.tone, StatusBadgeTone.success);
      expect(batchExpiryPresentation('2027-06-01', ar, at: at).label, 'قابلة للاستخدام');
    });
  });
}
