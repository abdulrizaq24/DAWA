import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/providers/locale_provider.dart';
import 'package:pharmacy_flutter/ui/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Feature B (comprehensive brief): the Settings danger zone for
/// the administrator pharmacy data reset.
///
/// The section is located structurally (icon/button/dialog types)
/// rather than by its new localization strings: the reset keys are
/// applied to app_localizations.dart centrally, and until then the
/// lookup renders the key names. The behaviors pinned here — the
/// section renders for an admin only, the confirmation dialog stays
/// disabled until RESET is typed exactly, and cancelling leaves the
/// data intact — are independent of the final wording.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-reset';
  const adminId = 'user-admin';
  const pharmacistId = 'user-pharm';

  late AppDatabase db;
  late Pharmacy pharmacyRow;
  late User adminRow;
  late User pharmacistRow;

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
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('apotek1'),
            licenseNumber: drift.Value('955944'),
            address: drift.Value('khartoum,sudan'),
            phone: drift.Value('0895325637936'),
            email: drift.Value('apotek1@example.com'),
            country: drift.Value('Sudan'),
            currency: drift.Value('USD'),
            timezone: drift.Value('Africa/Khartoum'),
            logoUrl: drift.Value('https://example.com/logo.png'),
            markupPercentX100: drift.Value(3000),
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
        .into(db.roles)
        .insert(
          const RolesCompanion(
            id: drift.Value('role-pharmacist'),
            name: drift.Value(RoleName.pharmacist),
          ),
        );
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value(adminId),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-admin'),
            name: drift.Value('Admin'),
            username: drift.Value('admin'),
            passwordHash: drift.Value('hash'),
          ),
        );
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value(pharmacistId),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-pharmacist'),
            name: drift.Value('Pharmacist'),
            username: drift.Value('pharm'),
            passwordHash: drift.Value('hash'),
          ),
        );
    adminRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals(adminId))).getSingle();
    pharmacistRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals(pharmacistId))).getSingle();

    // One operational row so the impact summary has something to
    // count and the cancel test has data to protect.
    await db
        .into(db.patients)
        .insert(
          const PatientsCompanion(
            id: drift.Value('pat-1'),
            pharmacyId: drift.Value(pharmacyId),
            patientNumber: drift.Value('PAT-000001'),
            firstName: drift.Value('Test'),
          ),
        );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<void> pumpPage(WidgetTester tester, {User? user}) async {
    tester.view.physicalSize = const Size(1600, 1100);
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
              AuthState(
                currentUser: user ?? adminRow,
                currentPharmacy: pharmacyRow,
              ),
            ),
          ),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            final locale = ref.watch(localeProvider);
            return MaterialApp(
              locale: locale,
              supportedLocales: const [Locale('en'), Locale('ar')],
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: const SettingsPage(),
            );
          },
        ),
      ),
    );
    await settle(tester);
  }

  Finder resetButton() =>
      find.widgetWithIcon(ElevatedButton, Icons.delete_forever_outlined);

  Finder dialogConfirmButton() => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(ElevatedButton),
  );

  /// The dialog's input — scoped to the dialog because every
  /// TextFormField on the page wraps a TextField of its own.
  Finder dialogTextField() => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(TextField),
  );

  Future<void> scrollToResetSection(WidgetTester tester) async {
    // scrollUntilVisible is unusable here (the page tree contains
    // more than one Scrollable); drag to the bottom, then let
    // ensureVisible fine-tune the button into the viewport.
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -4000),
    );
    await settle(tester);
    await tester.ensureVisible(resetButton());
    await settle(tester);
  }

  testWidgets('reset section renders for an admin with live impact', (
    tester,
  ) async {
    await pumpPage(tester);
    await scrollToResetSection(tester);

    expect(find.byIcon(Icons.delete_forever_outlined), findsWidgets);
    expect(resetButton(), findsOneWidget);
    // The seeded patient shows up in the impact counts (a "1" count
    // row and a "1" total both render in the section).
    expect(
      find.descendant(
        of: find.byType(SettingsPage),
        matching: find.text('1'),
      ),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('reset section is not offered to a pharmacist', (tester) async {
    await pumpPage(tester, user: pharmacistRow);
    // Scroll to the very bottom: the danger zone must not appear.
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -4000),
    );
    await settle(tester);
    expect(find.byIcon(Icons.delete_forever_outlined), findsNothing);
    expect(resetButton(), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('confirmation dialog requires typing RESET exactly', (
    tester,
  ) async {
    await pumpPage(tester);
    await scrollToResetSection(tester);

    await tester.tap(resetButton());
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(dialogTextField(), findsOneWidget);

    ElevatedButton confirm() => tester.widget(dialogConfirmButton());
    expect(confirm().onPressed, isNull, reason: 'empty input must not arm');

    await tester.enterText(dialogTextField(), 'reset');
    await tester.pump();
    expect(
      confirm().onPressed,
      isNull,
      reason: 'lowercase "reset" must not arm the confirmation',
    );

    await tester.enterText(dialogTextField(), 'RESET ');
    await tester.pump();
    expect(
      confirm().onPressed,
      isNull,
      reason: 'a trailing space must not arm the confirmation',
    );

    await tester.enterText(dialogTextField(), 'RESET');
    await tester.pump();
    expect(
      confirm().onPressed,
      isNotNull,
      reason: 'exact "RESET" arms the confirmation',
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('cancelling the confirmation dialog leaves data intact', (
    tester,
  ) async {
    await pumpPage(tester);
    await scrollToResetSection(tester);

    await tester.tap(resetButton());
    await settle(tester);
    await tester.enterText(dialogTextField(), 'RESET');
    await tester.pump();

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TextButton, 'Cancel'),
      ),
    );
    await settle(tester);

    expect(find.byType(AlertDialog), findsNothing);
    final patients = await db.select(db.patients).get();
    expect(patients, hasLength(1), reason: 'cancel must not delete');
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
