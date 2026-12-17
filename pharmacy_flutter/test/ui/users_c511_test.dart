import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/app/theme.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/formatters.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/storage_values.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/auth_service.dart';
import 'package:pharmacy_flutter/services/user_management_service.dart';
import 'package:pharmacy_flutter/ui/shared/status_badge.dart';
import 'package:pharmacy_flutter/ui/users/users_page.dart';

/// C-5.11 User Management visual redesign coverage: the emerald
/// header tile + Create User action, the horizontal user cards
/// (avatar initial, @username • last login, role/status badges, the
/// three existing account actions), the neutral-grey Inactive badge
/// (C-5.7 precedent — inactivity is a lifecycle state, not an error),
/// and the narrow-width card layout. All flows run against the real
/// [UserManagementService], so the service-enforced protections
/// (Admin-only, self-deactivation safeguard, password hashing,
/// credential-free audit payloads) are exercised through the UI.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

/// A [UserManagementService] whose list load resolves empty. Used
/// only for the role-gate render test: the page's denied branch has
/// no listener on its stored future, so a future that errors there
/// would surface as an unhandled async error in the test zone. The
/// service-level rejection itself is asserted against the REAL
/// service in the same test.
class EmptyUserManagementService extends UserManagementService {
  EmptyUserManagementService(super.db, super.authDao, super.auditDao);

  @override
  Future<List<ManagedUser>> listUsers(String actorId) async => const [];
}

void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late AuditDao auditDao;
  late AuthService authService;
  late UserManagementService userService;

  late User admin;
  late Pharmacy pharmacyRow;
  late String pharmacyId;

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
    authDao = AuthDao(db);
    auditDao = AuditDao(db);
    authService = AuthService(authDao);
    userService = UserManagementService(db, authDao, auditDao);

    admin = await authService.setupInitialPharmacy(
      pharmacyName: 'PharmaCare Test',
      adminName: 'Root Admin',
      adminUsername: 'admin',
      adminPassword: 'admin-pass',
    );
    pharmacyRow = (await authDao.getPharmacy())!;
    pharmacyId = pharmacyRow.id;
    PharmacyRuntimeConfig.apply(pharmacyRow);
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    User? user,
    Size size = const Size(1280, 800),
    Locale locale = const Locale('en'),
    bool stubUsersService = false,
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
                currentUser: user ?? admin,
                currentPharmacy: pharmacyRow,
              ),
            ),
          ),
          if (stubUsersService)
            userManagementServiceProvider.overrideWithValue(
              EmptyUserManagementService(db, authDao, auditDao),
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
          home: const UsersPage(),
        ),
      ),
    );
    await settle(tester);
  }

  /// The card subtree for the user with [name].
  Finder cardFor(String name) =>
      find.ancestor(of: find.text(name), matching: find.byType(Card));

  testWidgets('cards render identity, last login, and never-logged-in '
      'fallback', (tester) async {
    // A pharmacist who has logged in (lastLoginAt is stamped by
    // AuthService) and one who never has.
    final siti = await userService.createUser(
      admin.id,
      name: 'Siti Apoteker',
      username: 'siti',
      password: 'siti-pass',
      role: RoleName.pharmacist,
    );
    await userService.createUser(
      admin.id,
      name: 'Budi Baru',
      username: 'budi',
      password: 'budi-pass',
      role: RoleName.pharmacist,
    );
    await authService.login('siti', 'siti-pass');
    final sitiStored = await authDao.getUserById(siti.id);
    expect(sitiStored!.lastLoginAt, isNotNull);

    await pumpPage(tester);

    expect(find.text('User Management'), findsOneWidget);
    expect(
      find.text('Manage staff accounts, roles, and account status'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.people_outlined), findsOneWidget);
    expect(find.text('Create User'), findsOneWidget);

    expect(find.text('Root Admin'), findsOneWidget);
    expect(find.text('Siti Apoteker'), findsOneWidget);
    expect(find.text('Budi Baru'), findsOneWidget);

    final expectedLogin =
        '@siti • Last Login: '
        '${AppFormatters.dateTime(msToDateTime(sitiStored.lastLoginAt!))}';
    expect(find.text(expectedLogin), findsOneWidget);
    expect(find.text('@budi • Last Login: Never'), findsOneWidget);

    // Avatar initial is the uppercased first letter of the name.
    expect(
      find.descendant(of: cardFor('Siti Apoteker'), matching: find.text('S')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('role and status badges render; inactive badge uses the '
      'neutral tone, not the error tone', (tester) async {
    final siti = await userService.createUser(
      admin.id,
      name: 'Siti Apoteker',
      username: 'siti',
      password: 'siti-pass',
      role: RoleName.pharmacist,
    );
    await userService.setUserActive(admin.id, siti.id, false);

    await pumpPage(tester);

    final adminCard = cardFor('Root Admin');
    expect(
      find.descendant(of: adminCard, matching: find.text('Admin')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: adminCard, matching: find.text('Active')),
      findsOneWidget,
    );

    final sitiCard = cardFor('Siti Apoteker');
    expect(
      find.descendant(of: sitiCard, matching: find.text('Pharmacist')),
      findsOneWidget,
    );
    StatusBadge badgeLabeled(Finder card, String label) => tester
        .widgetList<StatusBadge>(
          find.descendant(of: card, matching: find.byType(StatusBadge)),
        )
        .singleWhere((b) => b.label == label);
    final inactiveBadge = badgeLabeled(sitiCard, 'Inactive');
    expect(inactiveBadge.backgroundColor, AppColors.background);
    expect(inactiveBadge.textColor, AppColors.textMuted);
    expect(inactiveBadge.backgroundColor, isNot(AppColors.errorContainer));
    expect(inactiveBadge.textColor, isNot(AppColors.error));

    // The active badge keeps the success tone.
    final activeBadge = badgeLabeled(adminCard, 'Active');
    expect(activeBadge.backgroundColor, AppColors.successContainer);
    expect(activeBadge.textColor, AppColors.success);
    await disposePage(tester);
  });

  testWidgets('three actions per card with tooltips; own deactivate '
      'button is disabled', (tester) async {
    await userService.createUser(
      admin.id,
      name: 'Siti Apoteker',
      username: 'siti',
      password: 'siti-pass',
      role: RoleName.pharmacist,
    );

    await pumpPage(tester);

    for (final name in ['Root Admin', 'Siti Apoteker']) {
      final card = cardFor(name);
      expect(
        find.descendant(of: card, matching: find.byTooltip('Edit User')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.byTooltip('Reset Password')),
        findsOneWidget,
      );
    }
    expect(find.byTooltip('Deactivate'), findsNWidgets(2));

    // The signed-in admin's own deactivate action is disabled (the UI
    // safeguard mirroring the service's self-protection rule); the
    // pharmacist's is enabled. Card button order: PIN (Feature D —
    // neither fixture user has a PIN, so no remove-PIN button),
    // edit, key, toggle.
    IconButton toggleFor(String name) => tester
        .widgetList<IconButton>(
          find.descendant(of: cardFor(name), matching: find.byType(IconButton)),
        )
        .toList()[3];
    expect(toggleFor('Root Admin').onPressed, isNull);
    expect(toggleFor('Siti Apoteker').onPressed, isNotNull);
    await disposePage(tester);
  });

  testWidgets('deactivating a pharmacist through the confirm dialog '
      'flips the badge to Inactive', (tester) async {
    await userService.createUser(
      admin.id,
      name: 'Siti Apoteker',
      username: 'siti',
      password: 'siti-pass',
      role: RoleName.pharmacist,
    );

    await pumpPage(tester);
    expect(
      find.descendant(
        of: cardFor('Siti Apoteker'),
        matching: find.text('Active'),
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.descendant(
        of: cardFor('Siti Apoteker'),
        matching: find.byTooltip('Deactivate'),
      ),
    );
    await settle(tester);
    // The existing confirmation dialog gates the operation.
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Confirm'));
    await settle(tester);

    expect(
      find.descendant(
        of: cardFor('Siti Apoteker'),
        matching: find.text('Inactive'),
      ),
      findsOneWidget,
    );
    final stored = await userService.listUsers(admin.id);
    expect(stored.singleWhere((u) => u.username == 'siti').isActive, isFalse);
    await disposePage(tester);
  });

  testWidgets('create user through the dialog adds a card and the new '
      'account can log in', (tester) async {
    await pumpPage(tester);
    expect(find.text('Siti Apoteker'), findsNothing);

    await tester.tap(find.text('Create User'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField).at(0),
      ),
      'Siti Apoteker',
    );
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField).at(1),
      ),
      'siti',
    );
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField).at(2),
      ),
      'siti-pass',
    );
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Save'),
      ),
    );
    await settle(tester);

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Siti Apoteker'), findsOneWidget);
    // The password was hashed by the service: the account works via
    // the real login path.
    final loggedIn = await authService.login('siti', 'siti-pass');
    expect(loggedIn.username, 'siti');
    await disposePage(tester);
  });

  testWidgets('reset password through the key action: new password '
      'logs in, audit payload carries no credential material', (tester) async {
    final siti = await userService.createUser(
      admin.id,
      name: 'Siti Apoteker',
      username: 'siti',
      password: 'siti-pass',
      role: RoleName.pharmacist,
    );

    await pumpPage(tester);
    await tester.tap(
      find.descendant(
        of: cardFor('Siti Apoteker'),
        matching: find.byTooltip('Reset Password'),
      ),
    );
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField).at(0),
      ),
      'brand-new-1',
    );
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField).at(1),
      ),
      'brand-new-1',
    );
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Save'),
      ),
    );
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);

    await expectLater(
      authService.login('siti', 'siti-pass'),
      throwsA(anything),
    );
    final loggedIn = await authService.login('siti', 'brand-new-1');
    expect(loggedIn.id, siti.id);

    final rows = (await auditDao.getAll(pharmacyId, limit: 1000))
        .map((r) => r.log)
        .where((r) => r.action == 'user.password_reset')
        .toList();
    expect(rows, hasLength(1));
    expect(rows.single.oldValues, isNull);
    expect(rows.single.newValues, isNull);
    await disposePage(tester);
  });

  testWidgets('pharmacist is denied: service rejects listUsers and the '
      'page shows the access-denied state', (tester) async {
    final siti = await userService.createUser(
      admin.id,
      name: 'Siti Apoteker',
      username: 'siti',
      password: 'siti-pass',
      role: RoleName.pharmacist,
    );
    // Service layer: a pharmacist actor is rejected outright.
    await expectLater(
      userService.listUsers(siti.id),
      throwsA(isA<AuthorizationException>()),
    );

    // Page layer: the role gate renders the access-denied state
    // and none of the management UI.
    final sitiRow = await authDao.getUserById(siti.id);
    await pumpPage(tester, user: sitiRow, stubUsersService: true);
    expect(
      find.text('Access denied. This page is for administrators only.'),
      findsOneWidget,
    );
    expect(find.text('Create User'), findsNothing);
    expect(find.text('Root Admin'), findsNothing);
    await disposePage(tester);
  });

  testWidgets('no overflow at desktop, compact, and narrow widths; '
      'narrow cards stack badges and actions on a second row', (tester) async {
    await userService.createUser(
      admin.id,
      name: 'Siti Apoteker',
      username: 'siti',
      password: 'siti-pass',
      role: RoleName.pharmacist,
    );

    for (final size in [
      const Size(1280, 800),
      const Size(900, 600),
      const Size(640, 800),
    ]) {
      await pumpPage(tester, size: size);
      expect(find.text('Siti Apoteker'), findsOneWidget, reason: '$size');
      expect(find.byTooltip('Deactivate'), findsNWidgets(2), reason: '$size');
      expect(tester.takeException(), isNull, reason: '$size');
      await disposePage(tester);
    }

    // At 640 the card's action row sits BELOW the identity block:
    // the deactivate button's top is under the name's bottom.
    await pumpPage(tester, size: const Size(640, 800));
    final nameBottom = tester.getBottomLeft(find.text('Siti Apoteker')).dy;
    final toggleTop = tester
        .getTopLeft(
          find.descendant(
            of: cardFor('Siti Apoteker'),
            matching: find.byTooltip('Deactivate'),
          ),
        )
        .dy;
    expect(toggleTop, greaterThan(nameBottom));
    await disposePage(tester);
  });

  testWidgets('arabic RTL render smoke check', (tester) async {
    await userService.createUser(
      admin.id,
      name: 'Siti Apoteker',
      username: 'siti',
      password: 'siti-pass',
      role: RoleName.pharmacist,
    );

    await pumpPage(tester, locale: const Locale('ar'));
    expect(find.text('إدارة المستخدمين'), findsOneWidget);
    expect(find.text('Siti Apoteker'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
