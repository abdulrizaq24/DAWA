import 'dart:async';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/audit_log_service.dart' as audit;
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/ui/audit/audit_log_page.dart';
import 'package:pharmacy_flutter/ui/shared/load_error_state.dart';
import 'package:pharmacy_flutter/ui/shell/app_shell.dart';

/// Phase E5 widget coverage for the Audit Log Viewer: loading /
/// empty / error / success states, working retry, action filtering,
/// bounded Load-More pagination, Admin-only navigation (the real
/// [AppShell]), the service-layer refusal rendered for a pharmacist,
/// and Arabic rendering.
class FakeAuditLogService extends audit.AuditLogService {
  FakeAuditLogService(super.auditDao, super.authDao, super.authz);

  bool fail = false;
  Completer<void>? gate;
  final List<({String? action, int page})> entryCalls = [];

  @override
  Future<audit.AuditLogPage> getEntries(
    String actorId, {
    String? action,
    String? actorIdFilter,
    bool systemOnly = false,
    DateTime? fromDay,
    DateTime? toDay,
    int page = 0,
  }) async {
    entryCalls.add((action: action, page: page));
    final gate = this.gate;
    if (gate != null) await gate.future;
    if (fail) throw StateError('audit boom');
    return super.getEntries(
      actorId,
      action: action,
      actorIdFilter: actorIdFilter,
      systemOnly: systemOnly,
      fromDay: fromDay,
      toDay: toDay,
      page: page,
    );
  }
}

/// An [AuthNotifier] pinned to a fixed signed-in state (E4 harness
/// pattern).
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-audit-ui';

  late AppDatabase db;

  Future<void> seedUser({
    required String id,
    required String roleId,
    required RoleName role,
    required String name,
    required String username,
  }) async {
    await db
        .into(db.roles)
        .insert(
          RolesCompanion(id: drift.Value(roleId), name: drift.Value(role)),
        );
    await db
        .into(db.users)
        .insert(
          UsersCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            roleId: drift.Value(roleId),
            name: drift.Value(name),
            username: drift.Value(username),
            passwordHash: const drift.Value('hash'),
          ),
        );
  }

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

  Future<void> seedAdmin() => seedUser(
    id: 'user-admin',
    roleId: 'role-admin',
    role: RoleName.admin,
    name: 'Admin',
    username: 'admin',
  );

  Future<void> seedAuditRow({
    required String action,
    String? actorId = 'user-admin',
    String entityType = 'user',
    String? newValues,
    required int createdAt,
  }) {
    return db
        .into(db.auditLogs)
        .insert(
          AuditLogsCompanion(
            id: drift.Value(UuidGenerator.v4()),
            pharmacyId: const drift.Value(pharmacyId),
            actorId: drift.Value(actorId),
            action: drift.Value(action),
            entityType: drift.Value(entityType),
            newValues: drift.Value(newValues),
            createdAt: drift.Value(createdAt),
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
            name: drift.Value('Audit UI Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Widget app({
    required List<Override> overrides,
    required Widget home,
    Locale locale = const Locale('en'),
  }) {
    return ProviderScope(
      overrides: overrides,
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
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    required List<Override> overrides,
    required Widget home,
    Locale locale = const Locale('en'),
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      app(overrides: overrides, home: home, locale: locale),
    );
    await settle(tester);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  // -------------------------------------------------------------------
  // States
  // -------------------------------------------------------------------

  testWidgets('loading gate, then entries render newest first', (tester) async {
    await seedAdmin();
    await seedAuditRow(
      action: 'patient.created',
      entityType: 'patient',
      createdAt: 1000,
    );
    await seedAuditRow(action: 'user.created', createdAt: 2000);
    await seedAuditRow(
      action: 'database.backup_created',
      actorId: 'system',
      entityType: 'database_backup',
      newValues: '{"fileName":"b.db","sizeBytes":42}',
      createdAt: 3000,
    );

    final fake = FakeAuditLogService(
      AuditDao(db),
      AuthDao(db),
      AuthorizationService(AuthDao(db)),
    )..gate = Completer<void>();

    // C-5.13 presentation-only test adjustment: use the harness's
    // standard 1280x800 surface (as pumpPage does). At the default
    // 800x600 test surface the redesigned stacked filter toolbar
    // leaves a ~132 px list viewport, so the second and third seeded
    // entries fall offstage for the lazy ListView and cannot be
    // found without scrolling; every assertion below is unchanged.
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      app(
        overrides: [
          databaseProvider.overrideWithValue(db),
          auditLogServiceProvider.overrideWithValue(fake),
          await authOverrideFor('user-admin'),
        ],
        home: const AuditLogPage(),
      ),
    );
    await tester.pump();
    // Still gated: the spinner shows and no entry is rendered yet.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('User created'), findsNothing);

    fake.gate!.complete();
    await settle(tester);

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Database backup created'), findsOneWidget);
    expect(find.text('User created'), findsOneWidget);
    expect(find.text('Patient created'), findsOneWidget);
    // Newest (backup) renders above the oldest (patient).
    expect(
      tester.getTopLeft(find.text('Database backup created')).dy,
      lessThan(tester.getTopLeft(find.text('Patient created')).dy),
    );
    // Actor rendering: real name for the admin, System for the
    // actor-less backup row.
    expect(find.textContaining('Admin'), findsWidgets);
    expect(find.textContaining('System'), findsWidgets);
    // Sanitized summary only: the backup file name renders, and the
    // patient row shows no payload fields at all.
    expect(find.textContaining('b.db'), findsOneWidget);
    expect(find.text('3 events'), findsOneWidget);
    // The coverage notice is on the page.
    expect(find.textContaining('not a complete transaction'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('empty state is distinct from an error', (tester) async {
    await seedAdmin();
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        await authOverrideFor('user-admin'),
      ],
      home: const AuditLogPage(),
    );

    expect(find.byType(LoadErrorState), findsNothing);
    expect(
      find.text('No audit events match the current filters.'),
      findsOneWidget,
    );
    expect(find.text('0 events'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('error state retries and recovers', (tester) async {
    await seedAdmin();
    await seedAuditRow(action: 'user.created', createdAt: 1000);
    final fake = FakeAuditLogService(
      AuditDao(db),
      AuthDao(db),
      AuthorizationService(AuthDao(db)),
    )..fail = true;

    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        auditLogServiceProvider.overrideWithValue(fake),
        await authOverrideFor('user-admin'),
      ],
      home: const AuditLogPage(),
    );

    expect(find.byType(LoadErrorState), findsOneWidget);
    expect(find.text('User created'), findsNothing);
    expect(tester.takeException(), isNull);

    fake.fail = false;
    await tester.tap(find.text('Retry'));
    await settle(tester);

    expect(find.byType(LoadErrorState), findsNothing);
    expect(find.text('User created'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('a pharmacist session is refused by the service', (tester) async {
    await seedAdmin();
    await seedUser(
      id: 'user-pharmacist',
      roleId: 'role-pharmacist',
      role: RoleName.pharmacist,
      name: 'Pharmacist',
      username: 'pharmacist',
    );
    await seedAuditRow(action: 'user.created', createdAt: 1000);

    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        await authOverrideFor('user-pharmacist'),
      ],
      home: const AuditLogPage(),
    );

    // The page renders, but the service refuses the read
    // (Permission.viewAuditLog is Admin-only): honest error state,
    // no entries, no crash.
    expect(find.byType(LoadErrorState), findsOneWidget);
    expect(find.text('User created'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Filtering and pagination
  // -------------------------------------------------------------------

  testWidgets('action filter re-queries and narrows the list', (tester) async {
    await seedAdmin();
    await seedAuditRow(action: 'user.created', createdAt: 1000);
    await seedAuditRow(
      action: 'patient.created',
      entityType: 'patient',
      createdAt: 2000,
    );
    final fake = FakeAuditLogService(
      AuditDao(db),
      AuthDao(db),
      AuthorizationService(AuthDao(db)),
    );

    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        auditLogServiceProvider.overrideWithValue(fake),
        await authOverrideFor('user-admin'),
      ],
      home: const AuditLogPage(),
    );
    expect(find.text('Patient created'), findsOneWidget);
    expect(fake.entryCalls.last.action, isNull);

    // Open the action dropdown and choose "User created".
    await tester.tap(find.byType(DropdownButtonFormField<String?>).first);
    await settle(tester);
    await tester.tap(find.text('User created').last);
    await settle(tester);

    expect(fake.entryCalls.last.action, 'user.created');
    expect(find.text('User created'), findsWidgets);
    expect(find.text('Patient created'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('load more appends the next page, then disappears', (
    tester,
  ) async {
    await seedAdmin();
    for (var i = 0; i < 55; i++) {
      await seedAuditRow(action: 'user.activated', createdAt: 1000 + i);
    }
    final fake = FakeAuditLogService(
      AuditDao(db),
      AuthDao(db),
      AuthorizationService(AuthDao(db)),
    );

    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        auditLogServiceProvider.overrideWithValue(fake),
        await authOverrideFor('user-admin'),
      ],
      home: const AuditLogPage(),
    );

    expect(find.text('55 events'), findsOneWidget);
    expect(fake.entryCalls.map((c) => c.page), [0]);

    // The Load More tile sits below the lazy list's build window:
    // scroll it into view before interacting with it.
    await tester.dragUntilVisible(
      find.text('Load more'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    await settle(tester);
    expect(find.text('Load more'), findsOneWidget);

    await tester.tap(find.text('Load more'));
    await settle(tester);

    expect(fake.entryCalls.map((c) => c.page), [0, 1]);
    // All 55 rows are loaded now: no further page exists.
    expect(find.text('Load more'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Navigation (real AppShell)
  // -------------------------------------------------------------------

  Future<void> pumpShell(WidgetTester tester, String userId) async {
    tester.view.physicalSize = const Size(1280, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(path: '/', builder: (context, state) => const SizedBox()),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          await authOverrideFor(userId),
        ],
        child: MaterialApp.router(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          routerConfig: router,
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('admin sees the Audit Log nav entry', (tester) async {
    await seedAdmin();
    await pumpShell(tester, 'user-admin');
    expect(find.text('Audit Log'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('pharmacist does not see the Audit Log nav entry', (
    tester,
  ) async {
    await seedAdmin();
    await seedUser(
      id: 'user-pharmacist',
      roleId: 'role-pharmacist',
      role: RoleName.pharmacist,
      name: 'Pharmacist',
      username: 'pharmacist',
    );
    await pumpShell(tester, 'user-pharmacist');
    expect(find.text('Audit Log'), findsNothing);
    // Sanity: the shell itself rendered for the pharmacist.
    expect(find.text('Dashboard'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Arabic
  // -------------------------------------------------------------------

  testWidgets('arabic locale renders title, notice, and labels', (
    tester,
  ) async {
    await seedAdmin();
    await seedAuditRow(action: 'user.created', createdAt: 1000);
    await pumpPage(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(db),
        await authOverrideFor('user-admin'),
      ],
      home: const AuditLogPage(),
      locale: const Locale('ar'),
    );

    expect(find.text('سجل التدقيق'), findsOneWidget);
    expect(find.text('تم إنشاء مستخدم'), findsOneWidget);
    expect(find.textContaining('ليس سجلاً كاملاً'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
