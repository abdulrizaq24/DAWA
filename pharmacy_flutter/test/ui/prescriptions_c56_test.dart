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
import 'package:pharmacy_flutter/ui/prescriptions/prescriptions_page.dart';

/// C-5.6 Prescriptions visual redesign coverage: the four KPI
/// cards count the UNFILTERED prescription snapshot with the
/// milestone's status definitions (Dispensed = dispensed only;
/// Pending = pending + partially dispensed; the four buckets
/// partition the total); the toolbar filters (search / status /
/// date range) are client-side over the same snapshot; the row
/// actions stay exactly the pre-redesign Dispense/Cancel pair,
/// offered only on pending + partially dispensed rows.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-c56';

  late AppDatabase db;
  late Pharmacy pharmacyRow;
  late User adminRow;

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
            name: drift.Value('C56 Pharmacy'),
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
    adminRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();

    await db
        .into(db.categories)
        .insert(
          const CategoriesCompanion(
            id: drift.Value('cat-c56'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('General'),
          ),
        );
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: const drift.Value('med-c56'),
            pharmacyId: const drift.Value(pharmacyId),
            categoryId: const drift.Value('cat-c56'),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(100),
            ),
          ),
        );
    await db
        .into(db.patients)
        .insert(
          const PatientsCompanion(
            id: drift.Value('pat-c56-1'),
            pharmacyId: drift.Value(pharmacyId),
            patientNumber: drift.Value('P-0001'),
            firstName: drift.Value('Amina'),
            lastName: drift.Value('Hassan'),
          ),
        );
    await db
        .into(db.patients)
        .insert(
          const PatientsCompanion(
            id: drift.Value('pat-c56-2'),
            pharmacyId: drift.Value(pharmacyId),
            patientNumber: drift.Value('P-0002'),
            firstName: drift.Value('Budi'),
            lastName: drift.Value('Santoso'),
          ),
        );

    // Six prescriptions covering the KPI definitions: Total 6,
    // Dispensed 2, Pending 3 (pending x2 + partiallyDispensed),
    // Cancelled 1 — the buckets partition the total. RX-106 is
    // dated 40 days ago; the rest are dated today.
    final todayMs = DateTime.now().millisecondsSinceEpoch;
    final oldMs = DateTime.now()
        .subtract(const Duration(days: 40))
        .millisecondsSinceEpoch;
    final seeds = <(String, String, PrescriptionStatus, String, String, int)>[
      ('rx-1', 'RX-101', PrescriptionStatus.pending, 'pat-c56-1', 'dr. amin', todayMs),
      ('rx-2', 'RX-102', PrescriptionStatus.pending, 'pat-c56-2', 'dr. kioko', todayMs),
      (
        'rx-3',
        'RX-103',
        PrescriptionStatus.partiallyDispensed,
        'pat-c56-1',
        'dr. fathi',
        todayMs,
      ),
      ('rx-4', 'RX-104', PrescriptionStatus.dispensed, 'pat-c56-2', 'dr. amin', todayMs),
      ('rx-5', 'RX-105', PrescriptionStatus.dispensed, 'pat-c56-1', 'dr. sara', todayMs),
      ('rx-6', 'RX-106', PrescriptionStatus.cancelled, 'pat-c56-2', 'dr. kioko', oldMs),
    ];
    for (final (id, number, status, patientId, doctor, dateMs) in seeds) {
      await db
          .into(db.prescriptions)
          .insert(
            PrescriptionsCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value(pharmacyId),
              patientId: drift.Value(patientId),
              createdById: const drift.Value('user-admin'),
              prescriptionNumber: drift.Value(number),
              prescriberName: drift.Value(doctor),
              prescriptionDate: drift.Value(dateMs),
              status: drift.Value(status),
            ),
          );
      await db
          .into(db.prescriptionItems)
          .insert(
            PrescriptionItemsCompanion(
              id: drift.Value('item-$id'),
              prescriptionId: drift.Value(id),
              medicineId: const drift.Value('med-c56'),
              quantityPrescribed: drift.Value(
                ScaledValueConverter.quantityToStorage(10),
              ),
              directions: const drift.Value('3x1 after meals'),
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
              AuthState(currentUser: adminRow, currentPharmacy: pharmacyRow),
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
          home: PrescriptionsPage(),
        ),
      ),
    );
    await settle(tester);
  }

  /// KPI values are the only 26pt texts on the page; the status
  /// labels are shared with the row badges, so values are matched
  /// by their display size rather than by card ancestry.
  void expectKpiValue(String value) {
    expect(
      find.byWidgetPredicate(
        (w) => w is Text && w.data == value && w.style?.fontSize == 26,
      ),
      findsOneWidget,
      reason: 'a KPI card should show the value $value',
    );
  }

  testWidgets('KPI cards count the unfiltered snapshot by status', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(find.text('Total Prescriptions'), findsOneWidget);
    expectKpiValue('6'); // Total
    expectKpiValue('2'); // Dispensed (dispensed only)
    expectKpiValue('3'); // Pending (pending x2 + partially dispensed)
    expectKpiValue('1'); // Cancelled
    // All six rows listed under All Dates / All Status.
    for (final number in [
      'RX-101',
      'RX-102',
      'RX-103',
      'RX-104',
      'RX-105',
      'RX-106',
    ]) {
      expect(find.text(number), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('search narrows rows by number, patient, and prescriber', (
    tester,
  ) async {
    await pumpPage(tester);
    final field = find.byType(TextField);

    await tester.enterText(field, '103');
    await settle(tester);
    expect(find.text('RX-103'), findsOneWidget);
    expect(find.text('RX-101'), findsNothing);
    // KPIs are computed over the unfiltered snapshot.
    expectKpiValue('6');

    // Patient first name (the table's Patient column content).
    await tester.enterText(field, 'amina');
    await settle(tester);
    expect(find.text('RX-101'), findsOneWidget);
    expect(find.text('RX-103'), findsOneWidget);
    expect(find.text('RX-105'), findsOneWidget);
    expect(find.text('RX-102'), findsNothing);

    // Prescriber name.
    await tester.enterText(field, 'kioko');
    await settle(tester);
    expect(find.text('RX-102'), findsOneWidget);
    expect(find.text('RX-106'), findsOneWidget);
    expect(find.text('RX-101'), findsNothing);

    await tester.enterText(field, 'zzz-no-match');
    await settle(tester);
    expect(find.text('No data available.'), findsOneWidget);
    expect(find.text('RX-101'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('status filter narrows rows client-side', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.text('All Status'));
    await settle(tester);
    // 'Dispensed' also appears as the KPI card label and as the
    // two dispensed rows' badges; the menu item is the later match.
    await tester.tap(find.text('Dispensed').last);
    await settle(tester);
    expect(find.text('RX-104'), findsOneWidget);
    expect(find.text('RX-105'), findsOneWidget);
    expect(find.text('RX-101'), findsNothing);
    expect(find.text('RX-106'), findsNothing);
    // Filtering never changes the KPI counts.
    expectKpiValue('6');
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('date-range filter narrows rows client-side', (tester) async {
    await pumpPage(tester);
    expect(find.text('RX-106'), findsOneWidget);

    await tester.tap(find.text('All Dates'));
    await settle(tester);
    await tester.tap(find.text('7 Days'));
    await settle(tester);
    // RX-106 is 40 days old; the five today-dated rows remain.
    expect(find.text('RX-101'), findsOneWidget);
    expect(find.text('RX-105'), findsOneWidget);
    expect(find.text('RX-106'), findsNothing);
    expectKpiValue('6');
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('row action icons follow the pre-redesign visibility rules', (
    tester,
  ) async {
    await pumpPage(tester);
    // Dispense + Cancel are offered together, and only on the
    // pending x2 + partially dispensed rows.
    expect(find.byTooltip('Dispensing'), findsNWidgets(3));
    expect(find.byTooltip('Cancel Prescription'), findsNWidgets(3));
    // The dispensed x2 and cancelled rows keep the plain dash.
    expect(find.text('-'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  for (final size in [const Size(900, 600), const Size(1280, 800)]) {
    testWidgets(
      'no overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        await pumpPage(tester, size: size);
        expect(find.text('Total Prescriptions'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await disposePage(tester);
      },
    );
  }

  testWidgets('small height keeps every row reachable (760x540)', (
    tester,
  ) async {
    await pumpPage(tester, size: const Size(760, 540));
    expect(find.text('Total Prescriptions'), findsOneWidget);
    // The last row lives in the fixed-height table inside the
    // scrolling section: first scroll the section down so the
    // table is on screen, then scroll the table's own list until
    // the row is built — the two drags a user would make.
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -300),
    );
    await settle(tester);
    for (var i = 0; i < 8; i++) {
      if (find.text('RX-106').evaluate().isNotEmpty) break;
      await tester.drag(find.byType(ListView), const Offset(0, -150));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('RX-106'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
