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
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/providers/locale_provider.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/settings_service.dart';
import 'package:pharmacy_flutter/ui/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// C-5.10 Settings visual redesign coverage: the tinted section
/// panels, the two-column Pharmacy Profile arrangement on wide
/// layouts (one column when narrow), population from the stored
/// configuration, and — pinned against the unchanged service —
/// Save/Cancel semantics, the Admin-only editing gate, the personal
/// immediate-apply language switch, and the CURRENT currency
/// behavior (an Admin can change currency at any time: no
/// first-transaction lock exists in this workspace; that claimed
/// decision is a documented gap, not implemented behavior).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-c510';
  const adminId = 'user-admin';
  const pharmacistId = 'user-pharm';

  late AppDatabase db;
  late Pharmacy pharmacyRow;
  late User adminRow;
  late User pharmacistRow;
  late SettingsService settingsService;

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

    settingsService = SettingsService(
      db,
      AuthDao(db),
      AuditDao(db),
      AuthorizationService(AuthDao(db)),
    );
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    User? user,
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
              AuthState(
                currentUser: user ?? adminRow,
                currentPharmacy: pharmacyRow,
              ),
            ),
          ),
        ],
        // Mirrors app.dart: the MaterialApp locale follows
        // localeProvider, so a language switch re-renders the page.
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

  Finder textFieldAt(int index) => find.byType(TextFormField).at(index);
  Finder dropdownAt(int index) =>
      find.byType(DropdownButtonFormField<String>).at(index);

  String controllerText(WidgetTester tester, int index) =>
      tester.widget<TextFormField>(textFieldAt(index)).controller!.text;

  testWidgets('section panels render with titles and icons', (tester) async {
    await pumpPage(tester);

    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(
      find.text('Pharmacy profile, regional settings, currency and language'),
      findsOneWidget,
    );

    expect(find.text('Pharmacy Profile'), findsOneWidget);
    expect(find.byIcon(Icons.storefront_outlined), findsOneWidget);
    expect(find.text('Regional Settings'), findsOneWidget);
    expect(find.byIcon(Icons.location_on_outlined), findsOneWidget);
    expect(find.text('Currency'), findsWidgets);
    expect(find.byIcon(Icons.payments_outlined), findsOneWidget);
    expect(find.text('Pricing'), findsOneWidget);
    expect(find.byIcon(Icons.local_offer_outlined), findsOneWidget);
    expect(find.text('Language'), findsOneWidget);
    expect(find.byIcon(Icons.translate_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('profile and regional fields are two-column on wide screens', (
    tester,
  ) async {
    await pumpPage(tester);

    // Name (0) and License (1) share a row; Address (2) starts the
    // next row below them.
    final namePos = tester.getTopLeft(textFieldAt(0));
    final licensePos = tester.getTopLeft(textFieldAt(1));
    final addressPos = tester.getTopLeft(textFieldAt(2));
    expect((namePos.dy - licensePos.dy).abs(), lessThan(1.0));
    expect(licensePos.dx, greaterThan(namePos.dx));
    expect(addressPos.dy, greaterThan(namePos.dy));

    // Country (6) and the Timezone dropdown share a row.
    final countryPos = tester.getTopLeft(textFieldAt(6));
    final timezonePos = tester.getTopLeft(dropdownAt(0));
    expect((countryPos.dy - timezonePos.dy).abs(), lessThan(1.0));
    expect(timezonePos.dx, greaterThan(countryPos.dx));
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('fields are populated from the seeded configuration', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(controllerText(tester, 0), 'apotek1');
    expect(controllerText(tester, 1), '955944');
    expect(controllerText(tester, 2), 'khartoum,sudan');
    expect(controllerText(tester, 3), '0895325637936');
    expect(controllerText(tester, 4), 'apotek1@example.com');
    expect(controllerText(tester, 5), 'https://example.com/logo.png');
    expect(controllerText(tester, 6), 'Sudan');
    expect(controllerText(tester, 7), '30');
    expect(
      tester
          .widget<DropdownButtonFormField<String>>(dropdownAt(0))
          .initialValue,
      'Africa/Khartoum',
    );
    expect(
      tester
          .widget<DropdownButtonFormField<String>>(dropdownAt(1))
          .initialValue,
      'USD',
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('Save persists an edited name and writes the audit event', (
    tester,
  ) async {
    await pumpPage(tester);

    await tester.enterText(textFieldAt(0), 'Renamed Pharmacy');
    final saveButton = find.widgetWithText(ElevatedButton, 'Save');
    await tester.ensureVisible(saveButton);
    await tester.tap(saveButton);
    await settle(tester);

    expect(find.text('Settings saved.'), findsOneWidget);
    final config = await settingsService.getConfiguration(adminId);
    expect(config.name, 'Renamed Pharmacy');

    final auditRows = await (db.select(
      db.auditLogs,
    )..where((t) => t.action.equals('pharmacy.settings_updated'))).get();
    expect(auditRows, hasLength(1));
    expect(auditRows.single.actorId, adminId);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('Cancel restores the loaded values after edits', (tester) async {
    await pumpPage(tester);

    await tester.enterText(textFieldAt(0), 'Discard Me');
    await tester.enterText(textFieldAt(7), '45');
    expect(controllerText(tester, 0), 'Discard Me');
    expect(controllerText(tester, 7), '45');

    final cancelButton = find.widgetWithText(OutlinedButton, 'Cancel');
    await tester.ensureVisible(cancelButton);
    await tester.tap(cancelButton);
    await settle(tester);

    expect(controllerText(tester, 0), 'apotek1');
    expect(controllerText(tester, 7), '30');
    final config = await settingsService.getConfiguration(adminId);
    expect(config.name, 'apotek1');
    expect(config.markupPercentX100, 3000);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets(
    'pharmacist sees the admin-only note and disabled fields, no actions',
    (tester) async {
      await pumpPage(tester, user: pharmacistRow);

      expect(
        find.text(
          'Only administrators can change pharmacy-wide settings. '
          'You can view them and change your own language below.',
        ),
        findsOneWidget,
      );
      expect(tester.widget<TextFormField>(textFieldAt(0)).enabled, isFalse);
      expect(find.text('Save'), findsNothing);
      expect(find.text('Cancel'), findsNothing);
      // The stored values are still visible read-only.
      expect(controllerText(tester, 0), 'apotek1');
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    },
  );

  testWidgets('language switch applies immediately for a pharmacist', (
    tester,
  ) async {
    await pumpPage(tester, user: pharmacistRow);

    final arabicOption = find.text('العربية');
    await tester.ensureVisible(arabicOption);
    await tester.tap(arabicOption);
    await settle(tester);

    // The whole page re-rendered in Arabic (RTL) without any Save.
    expect(find.text('الإعدادات'), findsOneWidget);
    final titleElement = tester.element(find.text('الإعدادات'));
    expect(Directionality.of(titleElement), TextDirection.rtl);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('admin sees enabled fields and the actions row', (tester) async {
    await pumpPage(tester);

    expect(tester.widget<TextFormField>(textFieldAt(0)).enabled, isTrue);
    expect(find.text('Save'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.textContaining('Only administrators can change'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('currency change saves — no lock exists in this workspace', (
    tester,
  ) async {
    await pumpPage(tester);

    // The seeded pharmacy already has financial configuration in
    // place; the dropdown is nevertheless enabled and the change
    // persists. This pins the CURRENT behavior: the claimed
    // first-transaction currency lock is NOT implemented (C-5.10
    // reconciliation item 1 — a reported gap, not a behavior the
    // UI may fake).
    final currencyDropdown = dropdownAt(1);
    await tester.ensureVisible(currencyDropdown);
    await tester.tap(currencyDropdown);
    await settle(tester);
    // The menu opens scrolled to the selected code (USD, near the
    // end of the sorted list); UZS is its immediate neighbour and
    // therefore built in the menu's initial viewport.
    await tester.tap(find.text('UZS').last);
    await settle(tester);

    final saveButton = find.widgetWithText(ElevatedButton, 'Save');
    await tester.ensureVisible(saveButton);
    await tester.tap(saveButton);
    await settle(tester);

    expect(find.text('Settings saved.'), findsOneWidget);
    final config = await settingsService.getConfiguration(adminId);
    expect(config.currency, 'UZS');
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('no overflow at desktop and narrow widths; one column at 640', (
    tester,
  ) async {
    for (final size in const [
      Size(1440, 900),
      Size(1024, 800),
      Size(768, 900),
    ]) {
      await pumpPage(tester, size: size);
      expect(tester.takeException(), isNull, reason: 'overflow at $size');
      await disposePage(tester);
    }

    await pumpPage(tester, size: const Size(640, 1000));
    expect(tester.takeException(), isNull);
    // Narrow: License stacks BELOW Name (single column), and the
    // section panel is a strip above the form (title above fields).
    final namePos = tester.getTopLeft(textFieldAt(0));
    final licensePos = tester.getTopLeft(textFieldAt(1));
    expect(licensePos.dy, greaterThan(namePos.dy));
    final panelTitlePos = tester.getTopLeft(find.text('Pharmacy Profile'));
    expect(panelTitlePos.dy, lessThan(namePos.dy));
    await disposePage(tester);
  });

  testWidgets('arabic RTL renders without overflow at narrow width', (
    tester,
  ) async {
    await pumpPage(tester, size: const Size(640, 1000));

    final arabicOption = find.text('العربية');
    await tester.ensureVisible(arabicOption);
    await tester.tap(arabicOption);
    await settle(tester);

    expect(find.text('الإعدادات'), findsOneWidget);
    expect(find.text('ملف الصيدلية'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
