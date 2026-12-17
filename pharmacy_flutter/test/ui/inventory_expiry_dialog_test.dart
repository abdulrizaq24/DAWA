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
import 'package:pharmacy_flutter/ui/inventory/inventory_page.dart';

/// An [AuthNotifier] pinned to a fixed signed-in state (the
/// audit_log_page_test harness pattern).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

/// Feature B widget coverage: the batch-expiry correction action on
/// the Inventory batches tab — Admin-only visibility, the dialog's
/// mandatory-reason validation writing nothing, and a full
/// correction driven through the dialog landing in the database
/// with its audit row.
void main() {
  const pharmacyId = 'ph-ui-b';
  const categoryId = 'cat-ui-b';
  const medicineId = 'med-ui-b';
  const batchId = 'batch-ui-b';
  const adminId = 'user-admin-b';
  const pharmacistId = 'user-pharm-b';

  late AppDatabase db;

  String plusDays(int days) =>
      PharmacyTime.expiryDatePlusDays(PharmacyTime.todayExpiryString(), days);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('UI Pharmacy B'),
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
            id: drift.Value('role-admin-b'),
            name: drift.Value(RoleName.admin),
          ),
        );
    await db
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-pharm-b'),
            name: drift.Value(RoleName.pharmacist),
          ),
        );
    Future<void> seedUser(String id, String roleId) => db
        .into(db.users)
        .insert(
          UsersCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            roleId: drift.Value(roleId),
            name: drift.Value(id),
            username: drift.Value(id),
            passwordHash: const drift.Value('hash'),
          ),
        );
    await seedUser(adminId, 'role-admin-b');
    await seedUser(pharmacistId, 'role-pharm-b');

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
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(100),
            ),
          ),
        );
    await db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: const drift.Value(batchId),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: const drift.Value(medicineId),
            batchNumber: const drift.Value('B-UI-001'),
            expiryDate: drift.Value(plusDays(180)),
            purchasePrice: drift.Value(
              ScaledValueConverter.moneyToStorage(70),
            ),
            receivedQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(20),
            ),
            currentQuantity: drift.Value(
              ScaledValueConverter.quantityToStorage(20),
            ),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<Override> authOverrideFor(String userId) async {
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    final user = await (db.select(
      db.users,
    )..where((t) => t.id.equals(userId))).getSingle();
    return authStateProvider.overrideWith(
      (ref) => FixedAuthNotifier(
        ref,
        AuthState(currentUser: user, currentPharmacy: pharmacy),
      ),
    );
  }

  Future<void> settle(WidgetTester tester, [int rounds = 15]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> pumpPage(WidgetTester tester, String userId) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          await authOverrideFor(userId),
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
          home: InventoryPage(),
        ),
      ),
    );
    await settle(tester, 25);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<void> expandMedicine(WidgetTester tester) async {
    await tester.tap(find.text('Paracetamol 500mg'));
    await settle(tester, 10);
  }

  Future<String> storedExpiry() async {
    final batch = await (db.select(
      db.batches,
    )..where((t) => t.id.equals(batchId))).getSingle();
    return batch.expiryDate;
  }

  Future<int> correctionAuditCount() async {
    final rows = await (db.select(db.auditLogs)
          ..where((t) => t.action.equals('batch.expiry_corrected')))
        .get();
    return rows.length;
  }

  testWidgets('admin opens the dialog; empty reason blocks the save', (
    tester,
  ) async {
    await pumpPage(tester, adminId);
    await expandMedicine(tester);

    expect(find.byIcon(Icons.event_repeat_outlined), findsOneWidget);
    await tester.tap(find.byIcon(Icons.event_repeat_outlined));
    await settle(tester, 10);

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
      find.text('Correct Batch Expiry: Paracetamol 500mg'),
      findsOneWidget,
    );

    // Save with the reason left empty: inline validation, the dialog
    // stays open, and nothing reaches the database.
    await tester.tap(find.widgetWithText(ElevatedButton, 'Save Correction'));
    await settle(tester, 5);
    expect(find.text('Correction reason is required'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(await storedExpiry(), plusDays(180));
    expect(await correctionAuditCount(), 0);
    await disposePage(tester);
  });

  testWidgets('admin completes a correction through the dialog', (
    tester,
  ) async {
    await pumpPage(tester, adminId);
    await expandMedicine(tester);

    await tester.tap(find.byIcon(Icons.event_repeat_outlined));
    await settle(tester, 10);
    expect(find.byType(AlertDialog), findsOneWidget);

    final next = plusDays(365);
    await tester.enterText(
      find.byKey(const Key('expiryCorrectionDateField')),
      next,
    );
    await tester.enterText(
      find.byKey(const Key('expiryCorrectionReasonField')),
      'Supplier label misprint',
    );
    await tester.tap(find.widgetWithText(ElevatedButton, 'Save Correction'));
    await settle(tester, 20);

    expect(find.byType(AlertDialog), findsNothing);
    expect(await storedExpiry(), next);
    expect(await correctionAuditCount(), 1);
    await disposePage(tester);
  });

  testWidgets('pharmacist never sees the edit-expiry action', (tester) async {
    await pumpPage(tester, pharmacistId);
    await expandMedicine(tester);

    // The adjust action (both roles) is present; the Admin-only
    // expiry correction action is not rendered at all.
    expect(find.byIcon(Icons.edit_note), findsWidgets);
    expect(find.byIcon(Icons.event_repeat_outlined), findsNothing);
    await disposePage(tester);
  });
}
