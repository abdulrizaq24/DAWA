import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/patient_dao.dart';
import 'package:pharmacy_flutter/data/daos/prescription_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/patient_service.dart';
import 'package:pharmacy_flutter/ui/patients/patients_page.dart';

/// C-5.7 Patients visual redesign coverage: pastel initial avatars,
/// All/Active/Inactive pill filters over the unchanged service
/// search/filter semantics, the new client-side pagination footer,
/// the eye/edit/deactivate-activate row actions (the existing
/// lifecycle toggle — this application has NO patient archival),
/// and the pinned omission of any Last Visit column (no list-level
/// data source exists for it).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-c57';

  late AppDatabase db;
  late Pharmacy pharmacyRow;
  late User adminRow;
  late PatientService service;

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
            name: drift.Value('C57 Pharmacy'),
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

    service = PatientService(
      db,
      AuthDao(db),
      PatientDao(db),
      PrescriptionDao(db),
      SaleDao(db),
      AuditDao(db),
    );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<Patient> seedPatient(
    String firstName, {
    String? lastName,
    String? phone,
    bool active = true,
  }) async {
    final created = await service.createPatient(
      adminRow.id,
      PatientInput(firstName: firstName, lastName: lastName, phone: phone),
    );
    if (!active) {
      await service.setPatientActive(adminRow.id, created.id, false);
      return (await (db.select(
        db.patients,
      )..where((t) => t.id.equals(created.id))).getSingle());
    }
    return created;
  }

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
          home: PatientsPage(),
        ),
      ),
    );
    await settle(tester);
  }

  /// The toolbar pill for [label]: the first InkWell ancestor of the
  /// label text (the toolbar precedes the table in tree order, so
  /// this never resolves to a row's InkWell or badge).
  Finder pill(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(InkWell)).first;

  testWidgets('avatars show initials from the actual patient names', (
    tester,
  ) async {
    await seedPatient('Abdul', lastName: 'Hasan', phone: '0895 3256 3793');
    await seedPatient('Madonna', phone: '0812 0000 1111');
    await pumpPage(tester);

    expect(find.text('Abdul Hasan'), findsOneWidget);
    expect(find.text('AH'), findsOneWidget);
    expect(find.text('Madonna'), findsOneWidget);
    // Single-name rule: first two letters.
    expect(find.text('MA'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('table has the five reference columns and no Last Visit', (
    tester,
  ) async {
    await seedPatient('Abdul', lastName: 'Hasan');
    await pumpPage(tester);

    expect(find.text('Patient'), findsOneWidget);
    expect(find.text('Medical Record No.'), findsOneWidget);
    expect(find.text('Phone / WhatsApp'), findsOneWidget);
    expect(find.text('Status'), findsOneWidget);
    expect(find.text('Action'), findsOneWidget);
    // Pinned omission (C-5.7 premise correction 2): no list-level
    // last-visit data source exists, so the column must not appear.
    expect(find.text('Last Visit'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('status pills filter by activation state', (tester) async {
    await seedPatient('Active', lastName: 'One');
    await seedPatient('Inactive', lastName: 'Two', active: false);
    await pumpPage(tester);

    expect(find.text('Active One'), findsOneWidget);
    expect(find.text('Inactive Two'), findsOneWidget);

    await tester.tap(pill('Inactive'));
    await settle(tester);
    expect(find.text('Active One'), findsNothing);
    expect(find.text('Inactive Two'), findsOneWidget);

    await tester.tap(pill('Active'));
    await settle(tester);
    expect(find.text('Active One'), findsOneWidget);
    expect(find.text('Inactive Two'), findsNothing);

    await tester.tap(pill('All'));
    await settle(tester);
    expect(find.text('Active One'), findsOneWidget);
    expect(find.text('Inactive Two'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('search narrows by phone fragment (service search)', (
    tester,
  ) async {
    await seedPatient('Abdul', lastName: 'Hasan', phone: '0895 3256 3793');
    await seedPatient('Siti', lastName: 'Aminah', phone: '0896 7712 3345');
    await pumpPage(tester);

    await tester.enterText(find.byType(TextField), '3256');
    await settle(tester);
    expect(find.text('Abdul Hasan'), findsOneWidget);
    expect(find.text('Siti Aminah'), findsNothing);

    // The clear (x) action restores the full list.
    await tester.tap(find.byTooltip('Clear'));
    await settle(tester);
    expect(find.text('Abdul Hasan'), findsOneWidget);
    expect(find.text('Siti Aminah'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('pagination slices the list and resets on filter change', (
    tester,
  ) async {
    for (var i = 1; i <= 12; i++) {
      await seedPatient(
        'Patient${i.toString().padLeft(2, '0')}',
        lastName: 'Test',
      );
    }
    await pumpPage(tester);

    expect(find.text('Showing 1–10 of 12 patients'), findsOneWidget);
    expect(find.text('Patient01 Test'), findsOneWidget);
    expect(find.text('Patient11 Test'), findsNothing);
    expect(find.text('Patient12 Test'), findsNothing);

    await tester.tap(find.byTooltip('Next page'));
    await settle(tester);
    expect(find.text('Showing 11–12 of 12 patients'), findsOneWidget);
    expect(find.text('Patient11 Test'), findsOneWidget);
    expect(find.text('Patient12 Test'), findsOneWidget);
    expect(find.text('Patient01 Test'), findsNothing);

    // A filter change returns to page 1 (no invalid-page state).
    await tester.tap(pill('Active'));
    await settle(tester);
    expect(find.text('Showing 1–10 of 12 patients'), findsOneWidget);
    expect(find.text('Patient01 Test'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('row actions: view, edit, and the deactivate toggle', (
    tester,
  ) async {
    await seedPatient('Abdul', lastName: 'Hasan');
    await pumpPage(tester);

    expect(find.byTooltip('Patient Details'), findsOneWidget);
    expect(find.byTooltip('Edit Patient'), findsOneWidget);
    expect(find.byTooltip('Deactivate'), findsOneWidget);
    // No archival exists in this application: no archive action.
    expect(find.byTooltip('Archive'), findsNothing);

    // Deactivate runs the existing confirmation flow; completing it
    // flips the row to the Activate action.
    await tester.tap(find.byTooltip('Deactivate'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Confirm Cancellation'));
    await settle(tester);
    expect(find.byTooltip('Activate'), findsOneWidget);
    expect(find.byTooltip('Deactivate'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('no overflow at 900x600 and 1280x800', (tester) async {
    await seedPatient('Abdul', lastName: 'Hasan', phone: '0895 3256 3793');
    await seedPatient('Siti', lastName: 'Aminah', active: false);

    await pumpPage(tester, size: const Size(900, 600));
    expect(find.text('Abdul Hasan'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);

    await pumpPage(tester, size: const Size(1280, 800));
    expect(find.text('Abdul Hasan'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('small height keeps rows reachable (760x540)', (tester) async {
    await seedPatient('Abdul', lastName: 'Hasan');
    await pumpPage(tester, size: const Size(760, 540));
    expect(find.text('Abdul Hasan'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
