import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pharmacy_flutter/app/theme.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/ui/audit/audit_log_page.dart';
import 'package:pharmacy_flutter/ui/login/login_page.dart';
import 'package:pharmacy_flutter/ui/settings/settings_page.dart';
import 'package:pharmacy_flutter/ui/setup/setup_wizard_page.dart';
import 'package:pharmacy_flutter/ui/shared/adjust_stock_dialog.dart';
import 'package:pharmacy_flutter/ui/shared/cancel_confirmation_dialog.dart';
import 'package:pharmacy_flutter/ui/shared/change_password_dialog.dart';
import 'package:pharmacy_flutter/ui/shared/language_toggle.dart';
import 'package:pharmacy_flutter/ui/shared/load_error_state.dart';
import 'package:pharmacy_flutter/ui/shared/mini_bar_chart.dart';
import 'package:pharmacy_flutter/ui/shared/pin_authorization_dialog.dart';
import 'package:pharmacy_flutter/ui/shared/stat_card.dart';
import 'package:pharmacy_flutter/ui/shared/status_badge.dart';
import 'package:pharmacy_flutter/ui/shell/app_shell.dart';
import 'package:pharmacy_flutter/ui/users/users_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Phone-width (360dp, Galaxy A32 class) audit for the shell, the
/// shared UI layer, login, setup, settings, users and audit log.
/// Long names/usernames are seeded on purpose: real data is what
/// overflows, not the short placeholder strings desktop tests use.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-mobile';
  const longPharmacyName =
      'Al-Noor International Pharmacy and Medical Supplies Company';
  const longAdminName = 'Ahmed Fathi Suliman Elfaki Mohammed';
  const longUsername = 'ahmed.fathi.suliman.elfaki.admin';

  late AppDatabase db;
  late Pharmacy pharmacyRow;
  late User adminRow;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 80));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  /// Drags the first scrollable up in steps, asserting no layout
  /// exception (overflow etc.) surfaces at any scroll position.
  Future<void> scrollThrough(WidgetTester tester, {int steps = 10}) async {
    for (var i = 0; i < steps; i++) {
      final scrollables = find.byType(Scrollable);
      if (scrollables.evaluate().isEmpty) break;
      await tester.drag(
        scrollables.first,
        const Offset(0, -320),
        warnIfMissed: false,
      );
      await tester.pump(const Duration(milliseconds: 120));
      final scrollError = tester.takeException();
      if (scrollError != null) {
        debugPrint('scroll step $i error: $scrollError');
        if (scrollError is FlutterError) {
          for (final d in scrollError.diagnostics) {
            debugPrint(d.toStringDeep());
          }
        }
      }
      expect(scrollError, isNull, reason: 'exception while scrolling');
    }
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value(longPharmacyName),
            licenseNumber: drift.Value('LIC-2026-000123456'),
            address: drift.Value('123 Long Street Name, Khartoum, Sudan'),
            phone: drift.Value('+249 900 000 000'),
            email: drift.Value('pharmacy@example.com'),
            country: drift.Value('Sudan'),
            currency: drift.Value('SDG'),
            timezone: drift.Value('Africa/Khartoum'),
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
            id: drift.Value('user-admin'),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-admin'),
            name: drift.Value(longAdminName),
            username: drift.Value(longUsername),
            passwordHash: drift.Value('hash'),
            salesPinHash: drift.Value('pin-hash'),
            lastLoginAt: drift.Value(1766000000000),
          ),
        );
    // Inactive pharmacist with a stored photo and a sales PIN: the
    // widest user card (both badges, all five actions) and the
    // Change/Remove photo row in the edit dialog.
    await db
        .into(db.users)
        .insert(
          const UsersCompanion(
            id: drift.Value('user-pharm'),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-pharmacist'),
            name: drift.Value('Fatima Al-Zahraa Abdel Rahman Khalil'),
            username: drift.Value('fatima.alzahraa.pharmacist'),
            passwordHash: drift.Value('hash'),
            isActive: drift.Value(false),
            avatarPath: drift.Value('profile_photos/user-pharm.jpg'),
            salesPinHash: drift.Value('pin-hash'),
          ),
        );
    adminRow = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();
    for (var i = 0; i < 6; i++) {
      await db
          .into(db.auditLogs)
          .insert(
            AuditLogsCompanion(
              id: drift.Value(UuidGenerator.v4()),
              pharmacyId: const drift.Value(pharmacyId),
              actorId: const drift.Value('user-admin'),
              action: drift.Value(
                i.isEven ? 'user.created' : 'pharmacy.settings_updated',
              ),
              entityType: drift.Value(i.isEven ? 'user' : 'pharmacy'),
              createdAt: drift.Value(1766000000000 + i * 60000),
            ),
          );
    }
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  /// Visibility rule: a labeled action must exist in the tree and
  /// be scrollable into the viewport at 360dp.
  Future<void> expectVisible(WidgetTester tester, String label) async {
    final finder = find.textContaining(label);
    expect(finder, findsWidgets, reason: '"$label" must be present');
    await tester.ensureVisible(finder.first);
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.takeException(), isNull, reason: '"$label" visible');
  }

  List<Override> overrides({bool signedIn = true}) => [
    databaseProvider.overrideWithValue(db),
    authStateProvider.overrideWith(
      (ref) => FixedAuthNotifier(
        ref,
        signedIn
            ? AuthState(currentUser: adminRow, currentPharmacy: pharmacyRow)
            : AuthState(currentPharmacy: pharmacyRow),
      ),
    ),
  ];

  Future<void> pumpPage(
    WidgetTester tester,
    Widget home, {
    Size size = const Size(360, 800),
    Locale locale = const Locale('en'),
    bool signedIn = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(signedIn: signedIn),
        child: MaterialApp(
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.lightTheme,
          home: home,
        ),
      ),
    );
    await settle(tester);
    expect(tester.takeException(), isNull, reason: 'initial pump');
  }

  testWidgets('shell 360: drawer lists all 13 destinations, footer fits', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) => const SingleChildScrollView(
                child: SizedBox(height: 1200, child: Text('page body')),
              ),
            ),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: MaterialApp.router(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.lightTheme,
          routerConfig: router,
        ),
      ),
    );
    await settle(tester);
    expect(find.byType(AppBar), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsOneWidget);
    const labels = [
      'Dashboard',
      'Point of Sale (POS)',
      'Medicines & Categories',
      'Bulk Entry',
      'Purchases & Receiving',
      'Prescriptions',
      'Patients',
      'Inventory & Stock',
      'Reports & Analytics',
      'Settings',
      'Users',
      'Backups',
      'Audit Log',
    ];
    for (final label in labels) {
      expect(
        find.text(label, skipOffstage: false),
        findsWidgets,
        reason: 'drawer destination "$label"',
      );
    }
    // Scroll the drawer nav to the end; the user footer (long name
    // + long username + two icon actions) must stay intact.
    await scrollThrough(tester, steps: 4);
    expect(find.text(longAdminName), findsOneWidget);
    // Footer actions are labeled buttons in the drawer, not
    // icon-only: both labels present and reachable.
    await expectVisible(tester, 'Change Password');
    await expectVisible(tester, 'Sign Out');
    await tester.tap(find.text('Change Password'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    await disposePage(tester);
  });

  testWidgets('login 360 EN+AR: form scrolls without overflow', (tester) async {
    await pumpPage(tester, const LoginPage(), signedIn: false);
    expect(find.text('Welcome to DAWA'), findsOneWidget);
    for (final label in [
      'Username',
      'Password',
      'Forgot password?',
      'LOGIN',
      'English',
      'العربية',
    ]) {
      await expectVisible(tester, label);
    }
    await scrollThrough(tester, steps: 5);
    expect(find.text('Ahmed Fathi Suliman Elfaki'), findsOneWidget);
    // Forgot-password dialog fits too.
    await tester.ensureVisible(find.text('Forgot password?'));
    await tester.tap(find.text('Forgot password?'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Close'));
    await settle(tester);
    await disposePage(tester);

    await pumpPage(
      tester,
      const LoginPage(),
      signedIn: false,
      locale: const Locale('ar'),
    );
    await scrollThrough(tester, steps: 5);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('setup 360 EN+AR: wizard scrolls without overflow', (
    tester,
  ) async {
    await pumpPage(tester, const SetupWizardPage(), signedIn: false);
    // Fresh-install first run: EVERY field, option and action
    // labeled and reachable at 360dp.
    for (final label in [
      'Initial System Setup',
      'English',
      'العربية',
      'Pharmacy Information',
      'Pharmacy Name',
      'License / SIPA Number',
      'Phone / WhatsApp',
      'Address',
      'Initial Administrator Account',
      'Administrator Full Name',
      'Username',
      'Password',
      'Complete Setup & Launch',
    ]) {
      await expectVisible(tester, label);
    }
    await scrollThrough(tester, steps: 6);
    expect(tester.takeException(), isNull);
    await disposePage(tester);

    await pumpPage(
      tester,
      const SetupWizardPage(),
      signedIn: false,
      locale: const Locale('ar'),
    );
    await scrollThrough(tester, steps: 6);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('settings 360: all sections + reset dialog fit', (tester) async {
    await pumpPage(tester, const SettingsPage());
    expect(find.text('Settings'), findsWidgets);
    for (final label in [
      'Pharmacy Profile',
      'Regional Settings',
      'Currency',
      'Pricing',
      'Language',
      'English',
      'العربية',
      'Cancel',
      'Save',
      'Reset Pharmacy Data',
    ]) {
      await expectVisible(tester, label);
    }
    await scrollThrough(tester, steps: 6);
    // Danger zone reached; open its confirmation dialog.
    final resetButton = find.widgetWithText(
      ElevatedButton,
      'Reset Pharmacy Data',
    );
    expect(resetButton, findsOneWidget);
    await tester.ensureVisible(resetButton);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(resetButton);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Cancel'),
      ),
    );
    await settle(tester);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('settings 412 sanity: scrolls without overflow', (tester) async {
    await pumpPage(tester, const SettingsPage(), size: const Size(412, 915));
    await scrollThrough(tester, steps: 8);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('users 360: cards, create + edit dialogs fit', (tester) async {
    await pumpPage(tester, const UsersPage());
    expect(find.text(longAdminName), findsOneWidget);
    await scrollThrough(tester, steps: 4);
    expect(find.text('Fatima Al-Zahraa Abdel Rahman Khalil'), findsOneWidget);

    // Every account action is a labeled button at 360dp (admin
    // card: PIN set, so Reset + Remove both show; Deactivate is
    // visible even though disabled for self).
    for (final label in [
      'Create User',
      'Reset Sales PIN',
      'Remove Sales PIN',
      'Edit User',
      'Reset Password',
      'Deactivate',
      'Activate',
    ]) {
      await expectVisible(tester, label);
    }

    // Create dialog (photo row + fields + role dropdown).
    await tester.ensureVisible(find.text('Create User'));
    await tester.tap(find.text('Create User'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await scrollThrough(tester, steps: 3);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await settle(tester);

    // Edit dialog for the pharmacist: Change/Remove photo row.
    final editButtons = find.text('Edit User');
    await tester.ensureVisible(editButtons.last);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(editButtons.last);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Change Photo'), findsOneWidget);
    expect(find.text('Remove Photo'), findsOneWidget);
    await scrollThrough(tester, steps: 3);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('users 360 AR: cards fit RTL', (tester) async {
    await pumpPage(tester, const UsersPage(), locale: const Locale('ar'));
    await scrollThrough(tester, steps: 4);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('audit 360: filters + entries scroll without overflow', (
    tester,
  ) async {
    await pumpPage(tester, const AuditLogPage());
    expect(find.text('Audit Log'), findsOneWidget);
    for (final label in ['Action', 'Actor', 'From', 'To']) {
      await expectVisible(tester, label);
    }
    // Picking a From date reveals the labeled Clear action.
    await tester.ensureVisible(find.text('From'));
    await tester.tap(find.text('From'));
    await settle(tester);
    expect(find.byType(DatePickerDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('OK'));
    await settle(tester);
    await expectVisible(tester, 'Clear');
    await tester.tap(find.text('Clear'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await scrollThrough(tester, steps: 6);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('shared dialogs 360: PIN, adjust, first batch, cancel, '
      'change password', (tester) async {
    final batch = Batche(
      id: 'batch-1',
      pharmacyId: pharmacyId,
      medicineId: 'med-1',
      batchNumber: 'BATCH-2026-000123456789',
      expiryDate: '2020-01-01', // expired: warning banner shows
      purchasePrice: 7000,
      receivedQuantity: 100000,
      currentQuantity: 50000,
      receivedAt: 1766000000000,
      createdAt: 1766000000000,
      updatedAt: 1766000000000,
    );
    await pumpPage(
      tester,
      Scaffold(
        body: Consumer(
          builder: (context, ref, _) => ListView(
            children: [
              TextButton(
                onPressed: () => showPinAuthorizationDialog<bool>(
                  context,
                  onAuthorize: (pin) async => true,
                ),
                child: const Text('open pin'),
              ),
              TextButton(
                onPressed: () => showAdjustStockDialog(
                  context,
                  medicineId: 'med-1',
                  medicineName: 'Paracetamol 500mg Extra Strength Tablets Pack',
                  baseUnit: 'Strip',
                  batch: batch,
                  mode: StockAdjustMode.delete,
                ),
                child: const Text('open adjust'),
              ),
              TextButton(
                onPressed: () => showFirstBatchDialog(
                  context,
                  medicineId: 'med-1',
                  medicineName: 'Paracetamol 500mg Extra Strength Tablets Pack',
                ),
                child: const Text('open first batch'),
              ),
              TextButton(
                onPressed: () => showCancelConfirmationDialog(
                  context: context,
                  title: 'Cancel this prescription permanently?',
                  message:
                      'This will cancel the prescription and return all '
                      'dispensed stock to inventory. This cannot be undone.',
                ),
                child: const Text('open cancel'),
              ),
              TextButton(
                onPressed: () =>
                    showChangePasswordDialog(context, ref, 'user-admin'),
                child: const Text('open password'),
              ),
            ],
          ),
        ),
      ),
    );

    for (final opener in [
      'open pin',
      'open adjust',
      'open first batch',
      'open cancel',
      'open password',
    ]) {
      await tester.tap(find.text(opener));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget, reason: opener);
      expect(tester.takeException(), isNull, reason: '$opener open');
      // Every dialog action labeled (Cancel + its confirm label).
      expect(find.text('Cancel'), findsOneWidget, reason: opener);
      const confirmLabels = {
        'open pin': 'Authorize',
        'open adjust': 'Delete Stock',
        'open first batch': 'Add Stock',
        'open cancel': 'Confirm Cancellation',
        'open password': 'Save',
      };
      expect(
        find.text(confirmLabels[opener]!),
        findsWidgets,
        reason: '$opener confirm label',
      );
      await scrollThrough(tester, steps: 2);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing, reason: '$opener close');
      expect(tester.takeException(), isNull, reason: '$opener closed');
    }
    await disposePage(tester);
  });

  testWidgets('shared widgets 360: stat card, badge, toggle, error, chart', (
    tester,
  ) async {
    await pumpPage(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Expanded(
                    child: StatCard(
                      title: 'Total Inventory Value (All Batches)',
                      value: 'SDG 1,234,567.89',
                      icon: Icons.inventory_2_outlined,
                      color: AppColors.primary,
                    ),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: StatCard(
                      title: 'Prescription Required Medicines',
                      value: '12,345',
                      icon: Icons.medication_outlined,
                      color: AppColors.warning,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Row(
                children: [
                  Flexible(
                    child: StatusBadge(
                      label: 'Prescription Required',
                      backgroundColor: AppColors.warningContainer,
                      textColor: AppColors.warningText,
                    ),
                  ),
                  SizedBox(width: 8),
                  Flexible(
                    child: StatusBadge(
                      label: 'Manual price override active',
                      backgroundColor: AppColors.infoContainer,
                      textColor: AppColors.info,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const LanguageToggle(),
              const SizedBox(height: 16),
              const LanguageToggle(compact: true),
              const SizedBox(height: 16),
              MiniBarChart(
                values: const [3, 9, 4, 12, 7, 15, 6, 10, 5, 11, 8, 14],
                labels: const [
                  'Jan',
                  'Feb',
                  'Mar',
                  'Apr',
                  'May',
                  'Jun',
                  'Jul',
                  'Aug',
                  'Sep',
                  'Oct',
                  'Nov',
                  'Dec',
                ],
              ),
              const SizedBox(height: 16),
              LoadErrorState(onRetry: () {}),
            ],
          ),
        ),
      ),
    );
    await scrollThrough(tester, steps: 3);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('settings+audit 360 AR: scroll without overflow', (tester) async {
    await pumpPage(tester, const SettingsPage(), locale: const Locale('ar'));
    await scrollThrough(tester, steps: 12);
    expect(tester.takeException(), isNull);
    await disposePage(tester);

    await pumpPage(tester, const AuditLogPage(), locale: const Locale('ar'));
    await scrollThrough(tester, steps: 5);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('shared dialogs 360 AR: PIN + adjust fit RTL', (tester) async {
    final batch = Batche(
      id: 'batch-1',
      pharmacyId: pharmacyId,
      medicineId: 'med-1',
      batchNumber: 'BATCH-2026-000123456789',
      expiryDate: '2020-01-01',
      purchasePrice: 7000,
      receivedQuantity: 100000,
      currentQuantity: 50000,
      receivedAt: 1766000000000,
      createdAt: 1766000000000,
      updatedAt: 1766000000000,
    );
    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => ListView(
            children: [
              TextButton(
                onPressed: () => showPinAuthorizationDialog<bool>(
                  context,
                  onAuthorize: (pin) async => true,
                ),
                child: const Text('open pin'),
              ),
              TextButton(
                onPressed: () => showAdjustStockDialog(
                  context,
                  medicineId: 'med-1',
                  medicineName: 'Paracetamol 500mg Extra Strength Tablets',
                  baseUnit: 'Strip',
                  batch: batch,
                ),
                child: const Text('open adjust'),
              ),
            ],
          ),
        ),
      ),
      locale: const Locale('ar'),
    );
    for (final opener in ['open pin', 'open adjust']) {
      await tester.tap(find.text(opener));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget, reason: opener);
      expect(tester.takeException(), isNull, reason: '$opener AR open');
      await scrollThrough(tester, steps: 2);
      await tester.tap(find.text('إلغاء'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing, reason: opener);
    }
    await disposePage(tester);
  });

  testWidgets('shell 360 AR: drawer opens RTL without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) =>
                  const SizedBox.expand(child: Text('page body')),
            ),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: MaterialApp.router(
          locale: const Locale('ar'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.lightTheme,
          routerConfig: router,
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.byType(Drawer))),
      TextDirection.rtl,
    );
    await scrollThrough(tester, steps: 4);
    expect(find.byIcon(Icons.logout), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
