import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/app/theme.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/formatters.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/audit_log_service.dart'
    hide AuditLogPage;
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/ui/audit/audit_log_page.dart';

/// C-5.13 Audit Log visual redesign coverage: the reference card
/// composition (category icon tile, pale-green timestamp badge with
/// the identical formatted timestamp), deterministic category-icon
/// mapping, filter/count/pagination preservation against the real
/// service, pharmacy-day date filtering, payload safety (reasons and
/// credential material never render), and the read-only integrity
/// guarantee — viewing and filtering must not mutate a single stored
/// audit row.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-audit-c513';

  late AppDatabase db;

  int ms(int y, int mo, int d, int h, [int mi = 0]) =>
      DateTime.utc(y, mo, d, h, mi).millisecondsSinceEpoch;

  // The page's date picker returns a device-local midnight and the
  // service interprets that instant's PHARMACY day
  // (PharmacyTime.dayRangeMs). The local day cell to tap for a target
  // pharmacy day therefore depends on the host timezone: it is the
  // first local date whose midnight falls inside the target pharmacy
  // day. (With the host at UTC+7 and the pharmacy at UTC+2, tapping
  // '18' picks local 18 Nov 00:00 = 17 Nov pharmacy time; the correct
  // cell is '19'. At UTC or Khartoum the cell is '18'.)
  String pickerDayCellFor(DateTime pharmacyDayInstant) {
    final startMs = PharmacyTime.dayRangeMs(pharmacyDayInstant).startMs;
    final startLocal = DateTime.fromMillisecondsSinceEpoch(startMs);
    var candidate = DateTime(
      startLocal.year,
      startLocal.month,
      startLocal.day,
    );
    if (candidate.millisecondsSinceEpoch < startMs) {
      candidate = DateTime(
        candidate.year,
        candidate.month,
        candidate.day + 1,
      );
    }
    return '${candidate.day}';
  }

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

  Future<void> seedAdmin() => seedUser(
    id: 'user-admin',
    roleId: 'role-admin',
    role: RoleName.admin,
    name: 'Admin',
    username: 'admin',
  );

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

  Future<void> seedAuditRow({
    required String action,
    String? actorId = 'user-admin',
    String entityType = 'user',
    String? oldValues,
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
            oldValues: drift.Value(oldValues),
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
            name: drift.Value('Audit C513 Pharmacy'),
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
        home: const AuditLogPage(),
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
    Locale locale = const Locale('en'),
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      app(
        overrides: [
          databaseProvider.overrideWithValue(db),
          await authOverrideFor('user-admin'),
        ],
        locale: locale,
      ),
    );
    await settle(tester);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Finder cardOf(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(Card));

  // -------------------------------------------------------------------
  // Card composition
  // -------------------------------------------------------------------

  testWidgets('cards render titles, actors, summaries, technical '
      'lines, and the pale-green timestamp badge', (tester) async {
    await seedAdmin();
    final backupAt = ms(2026, 11, 18, 9, 44);
    await seedAuditRow(
      action: 'database.backup_created',
      actorId: 'system',
      entityType: 'database_backup',
      newValues: '{"fileName":"b.db","sizeBytes":42}',
      createdAt: backupAt,
    );
    await seedAuditRow(
      action: 'medicine.price_overridden',
      entityType: 'medicine',
      newValues:
          '{"medicineName":"Amoxicillin","previousPrice":30000,'
          '"newPrice":3000,"reason":"SentinelOverrideReason"}',
      createdAt: ms(2026, 11, 18, 7, 26),
    );
    await seedAuditRow(
      action: 'medicine.created',
      entityType: 'medicine',
      newValues: '{"name":"mum"}',
      createdAt: ms(2026, 11, 18, 6, 0),
    );

    await pumpPage(tester);

    // Titles (localized action labels).
    expect(find.text('Database backup created'), findsOneWidget);
    expect(find.text('Medicine price overridden'), findsOneWidget);
    expect(find.text('Medicine created'), findsOneWidget);
    // Actor attribution: System for the actor-less row, the stored
    // user's name otherwise — never inferred from the session.
    expect(find.text('Actor: System'), findsOneWidget);
    expect(find.text('Actor: Admin'), findsWidgets);
    // Sanitized summaries, exactly as the formatter allowlists them.
    expect(find.text('File: b.db'), findsOneWidget);
    expect(find.text('Size (bytes): 42'), findsOneWidget);
    expect(find.text('Name: Amoxicillin'), findsOneWidget);
    expect(find.text('Name: mum'), findsOneWidget);
    final priceLine =
        'Price: ${AppFormatters.currency(ScaledValueConverter.storageToMoney(30000))}'
        ' → ${AppFormatters.currency(ScaledValueConverter.storageToMoney(3000))}';
    expect(find.text(priceLine), findsOneWidget);
    // The stored override reason is never part of the summary.
    expect(find.textContaining('Sentinel'), findsNothing);
    // Technical lines: raw action key · entity type, unrewritten.
    expect(
      find.text('database.backup_created · database_backup'),
      findsOneWidget,
    );
    expect(find.text('medicine.price_overridden · medicine'), findsOneWidget);
    expect(find.text('medicine.created · medicine'), findsOneWidget);

    // Timestamp badge: the SAME formatted string the pre-redesign
    // plain timestamp showed, inside a light-emerald pill with a
    // calendar icon, in the backup card.
    final expectedStamp = AppFormatters.dateTime(
      DateTime.fromMillisecondsSinceEpoch(backupAt),
    );
    final backupCard = cardOf('Database backup created');
    expect(
      find.descendant(of: backupCard, matching: find.text(expectedStamp)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: backupCard,
        matching: find.byIcon(Icons.calendar_month_outlined),
      ),
      findsOneWidget,
    );
    final pills = tester
        .widgetList<Container>(
          find.ancestor(
            of: find.text(expectedStamp),
            matching: find.byType(Container),
          ),
        )
        .where((c) {
          final d = c.decoration;
          return d is BoxDecoration && d.color == AppColors.lightEmerald;
        });
    expect(pills, isNotEmpty);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('category icons map deterministically per entity/action', (
    tester,
  ) async {
    await seedAdmin();
    final seeds = <(String, String, String?, IconData, String)>[
      // action, entityType, newValues, expected icon, expected title
      (
        'database.backup_created',
        'database_backup',
        '{"fileName":"b.db","sizeBytes":42}',
        Icons.storage_outlined,
        'Database backup created',
      ),
      (
        'medicine.price_overridden',
        'medicine',
        '{"medicineName":"Amoxicillin","previousPrice":30000,"newPrice":3000}',
        Icons.edit_outlined,
        'Medicine price overridden',
      ),
      (
        'medicine.created',
        'medicine',
        '{"name":"mum"}',
        Icons.medication_outlined,
        'Medicine created',
      ),
      (
        'purchase_order.cancelled',
        'purchase_order',
        '{"previousStatus":"ordered","newStatus":"cancelled"}',
        Icons.shopping_bag_outlined,
        'Purchase order cancelled',
      ),
      (
        'user.created',
        'user',
        '{"name":"New User","username":"newuser"}',
        Icons.people_outlined,
        'User created',
      ),
      (
        'pharmacy.settings_updated',
        'pharmacy',
        '{"currency":{"old":"SDG","new":"USD"}}',
        Icons.settings_outlined,
        'Pharmacy settings updated',
      ),
      (
        'prescription.dispensed',
        'prescription',
        '{"invoiceNumber":"INV-1","saleId":"s1",'
            '"items":[{"medicineName":"Med","quantity":2}]}',
        Icons.receipt_long_outlined,
        'Prescription dispensed',
      ),
      (
        'batch.expiry_corrected',
        'batch',
        '{"medicineId":"m1","previousExpiryDate":"2026-01-01",'
            '"newExpiryDate":"2027-01-01"}',
        Icons.inventory_2_outlined,
        'Batch expiry corrected',
      ),
      (
        'patient.created',
        'patient',
        null,
        Icons.person_outlined,
        'Patient created',
      ),
    ];
    for (var i = 0; i < seeds.length; i++) {
      final s = seeds[i];
      await seedAuditRow(
        action: s.$1,
        entityType: s.$2,
        newValues: s.$3,
        createdAt: ms(2026, 11, 18, 20) - i * 3600000,
      );
    }

    await pumpPage(tester);

    for (final s in seeds) {
      await tester.dragUntilVisible(
        find.text(s.$5),
        find.byType(ListView),
        const Offset(0, -200),
      );
      await settle(tester);
      expect(
        find.descendant(of: cardOf(s.$5), matching: find.byIcon(s.$4)),
        findsOneWidget,
        reason: '${s.$5} should carry the ${s.$4} category icon',
      );
    }
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Filters, count, pagination
  // -------------------------------------------------------------------

  testWidgets('action filter narrows the list; the count line is '
      'the filtered total', (tester) async {
    await seedAdmin();
    await seedAuditRow(
      action: 'user.created',
      newValues: '{"name":"A","username":"a"}',
      createdAt: ms(2026, 11, 18, 8),
    );
    await seedAuditRow(
      action: 'patient.created',
      entityType: 'patient',
      createdAt: ms(2026, 11, 18, 9),
    );
    await seedAuditRow(
      action: 'medicine.created',
      entityType: 'medicine',
      newValues: '{"name":"mum"}',
      createdAt: ms(2026, 11, 18, 10),
    );

    await pumpPage(tester);
    expect(find.text('3 events'), findsOneWidget);

    await tester.tap(find.byType(DropdownButtonFormField<String?>).first);
    await settle(tester);
    await tester.tap(find.text('User created').last);
    await settle(tester);

    expect(find.text('User created'), findsWidgets);
    expect(find.text('Patient created'), findsNothing);
    expect(find.text('Medicine created'), findsNothing);
    // The count is the service's filtered total, not a page-local
    // tally: exactly one row matches.
    expect(find.text('1 events'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('actor System filter shows only system events', (tester) async {
    await seedAdmin();
    await seedAuditRow(action: 'user.created', createdAt: ms(2026, 11, 18, 8));
    await seedAuditRow(
      action: 'database.backup_created',
      actorId: 'system',
      entityType: 'database_backup',
      newValues: '{"fileName":"b.db","sizeBytes":42}',
      createdAt: ms(2026, 11, 18, 9),
    );

    await pumpPage(tester);
    expect(find.text('2 events'), findsOneWidget);

    await tester.tap(find.byType(DropdownButtonFormField<String?>).last);
    await settle(tester);
    await tester.tap(find.text('System').last);
    await settle(tester);

    expect(find.text('Database backup created'), findsOneWidget);
    expect(find.text('User created'), findsNothing);
    expect(find.text('1 events'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('date range filters by pharmacy day; clear restores', (
    tester,
  ) async {
    await seedAdmin();
    // Pharmacy is Africa/Khartoum (UTC+2). The seeds straddle the
    // pharmacy-day boundary of the 15th of the CURRENT month on both
    // sides (the picker opens on the current month, so fixed past
    // dates would select the wrong month once the calendar moves on):
    //  A: 14th 10:00Z -> 14th Khartoum (outside)
    //  D: 14th 22:30Z -> 15th 00:30 Khartoum (inside)
    //  B: 15th 10:00Z -> 15th Khartoum (inside)
    //  C: 15th 23:30Z -> 16th 01:30 Khartoum (outside for To)
    final now = DateTime.now();
    final y = now.year;
    final mo = now.month;
    await seedAuditRow(action: 'user.created', createdAt: ms(y, mo, 14, 10));
    await seedAuditRow(
      action: 'patient.created',
      entityType: 'patient',
      createdAt: ms(y, mo, 14, 22, 30),
    );
    await seedAuditRow(
      action: 'medicine.created',
      entityType: 'medicine',
      newValues: '{"name":"mum"}',
      createdAt: ms(y, mo, 15, 10),
    );
    await seedAuditRow(
      action: 'user.activated',
      createdAt: ms(y, mo, 15, 23, 30),
    );

    await pumpPage(tester);
    expect(find.text('4 events'), findsOneWidget);

    // From = pharmacy day 15th (the picker opens on the current
    // month; the cell to tap is host-timezone dependent — see
    // pickerDayCellFor).
    final dayCell = pickerDayCellFor(DateTime.utc(y, mo, 15, 12));
    await tester.tap(find.widgetWithText(OutlinedButton, 'From'));
    await settle(tester);
    await tester.tap(find.text(dayCell));
    await tester.tap(find.text('OK'));
    await settle(tester);

    expect(find.text('3 events'), findsOneWidget);
    expect(find.text('User created'), findsNothing);
    expect(find.text('Patient created'), findsOneWidget);
    expect(find.text('Medicine created'), findsOneWidget);
    expect(find.text('User activated'), findsOneWidget);

    // To = pharmacy day 15th: only the two Khartoum-15th rows
    // remain.
    await tester.tap(find.widgetWithText(OutlinedButton, 'To'));
    await settle(tester);
    await tester.tap(find.text(dayCell));
    await tester.tap(find.text('OK'));
    await settle(tester);

    expect(find.text('2 events'), findsOneWidget);
    expect(find.text('User activated'), findsNothing);
    expect(find.text('Patient created'), findsOneWidget);
    expect(find.text('Medicine created'), findsOneWidget);

    // Clear restores the unfiltered list and total.
    await tester.tap(find.byIcon(Icons.clear));
    await settle(tester);
    expect(find.text('4 events'), findsOneWidget);
    expect(find.text('User created'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('load more appends; the count stays the filtered total', (
    tester,
  ) async {
    await seedAdmin();
    await seedAuditRow(
      action: 'patient.created',
      entityType: 'patient',
      createdAt: ms(2026, 11, 10, 8),
    );
    for (var i = 0; i < 54; i++) {
      await seedAuditRow(
        action: 'user.activated',
        createdAt: ms(2026, 11, 10, 9) + i * 60000,
      );
    }

    await pumpPage(tester);
    expect(find.text('55 events'), findsOneWidget);
    // The oldest row lives on page 2 (page size 50): not loaded yet.
    expect(find.text('Patient created'), findsNothing);

    await tester.dragUntilVisible(
      find.text('Load more'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    await settle(tester);
    await tester.tap(find.text('Load more'));
    await settle(tester);

    await tester.dragUntilVisible(
      find.text('Patient created'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    await settle(tester);
    expect(find.text('Patient created'), findsOneWidget);
    expect(find.text('Load more'), findsNothing);
    expect(find.text('55 events'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  // -------------------------------------------------------------------
  // Read-only integrity and payload safety
  // -------------------------------------------------------------------

  Future<String> auditSnapshot() async {
    final rows = await db.select(db.auditLogs).get();
    rows.sort((a, b) {
      final byTime = a.createdAt.compareTo(b.createdAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    return rows
        .map(
          (r) => [
            r.id,
            r.pharmacyId,
            r.actorId,
            r.action,
            r.entityType,
            r.entityId,
            r.oldValues,
            r.newValues,
            r.ipAddress,
            r.userAgent,
            r.createdAt,
          ].join('|'),
        )
        .join('\n');
  }

  testWidgets('read-only integrity: viewing and filtering never '
      'mutates a stored audit row', (tester) async {
    await seedAdmin();
    await seedAuditRow(
      action: 'user.created',
      newValues: '{"name":"A","username":"a"}',
      createdAt: ms(2026, 11, 18, 8),
    );
    await seedAuditRow(
      action: 'purchase_order.cancelled',
      entityType: 'purchase_order',
      newValues:
          '{"previousStatus":"ordered","newStatus":"cancelled",'
          '"reason":"SentinelPoReason"}',
      createdAt: ms(2026, 11, 18, 9),
    );
    await seedAuditRow(
      action: 'database.backup_created',
      actorId: 'system',
      entityType: 'database_backup',
      newValues: '{"fileName":"b.db","sizeBytes":42}',
      createdAt: ms(2026, 11, 18, 10),
    );
    for (var i = 0; i < 52; i++) {
      await seedAuditRow(
        action: 'user.activated',
        createdAt: ms(2026, 11, 18, 11) + i * 60000,
      );
    }

    final before = await auditSnapshot();
    final beforeCount = (await db.select(db.auditLogs).get()).length;

    await pumpPage(tester);
    // Exercise every read path the page offers: action filter,
    // actor filter, back to all, and Load More pagination.
    await tester.tap(find.byType(DropdownButtonFormField<String?>).first);
    await settle(tester);
    await tester.tap(find.text('User created').last);
    await settle(tester);
    await tester.tap(find.byType(DropdownButtonFormField<String?>).first);
    await settle(tester);
    await tester.tap(find.text('All actions').last);
    await settle(tester);
    await tester.tap(find.byType(DropdownButtonFormField<String?>).last);
    await settle(tester);
    await tester.tap(find.text('System').last);
    await settle(tester);
    await tester.tap(find.byType(DropdownButtonFormField<String?>).last);
    await settle(tester);
    await tester.tap(find.text('All actors').last);
    await settle(tester);
    await tester.dragUntilVisible(
      find.text('Load more'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    await settle(tester);
    await tester.tap(find.text('Load more'));
    await settle(tester);

    // No mutation affordances exist anywhere on the page.
    expect(find.byIcon(Icons.delete), findsNothing);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    expect(find.text('Delete'), findsNothing);
    expect(find.text('Clear history'), findsNothing);

    final after = await auditSnapshot();
    final afterCount = (await db.select(db.auditLogs).get()).length;
    expect(afterCount, beforeCount);
    expect(after, before);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('payload safety: reasons and credential material '
      'never render', (tester) async {
    await seedAdmin();
    await seedAuditRow(
      action: 'purchase_order.cancelled',
      entityType: 'purchase_order',
      newValues:
          '{"previousStatus":"ordered","newStatus":"cancelled",'
          '"reason":"SentinelPoReason"}',
      createdAt: ms(2026, 11, 18, 10),
    );
    await seedAuditRow(
      action: 'batch.expiry_corrected',
      entityType: 'batch',
      newValues:
          '{"medicineId":"m1","previousExpiryDate":"2026-01-01",'
          '"newExpiryDate":"2027-01-01","reason":"SentinelCorrectionReason"}',
      createdAt: ms(2026, 11, 18, 9),
    );
    await seedAuditRow(
      action: 'user.password_reset',
      entityType: 'user',
      // Hostile payload: the real writer stores NO payload for
      // password actions; even if one existed, nothing may render.
      newValues:
          '{"password":"SentinelPassword123",'
          '"newPasswordHash":"SentinelHashValue"}',
      createdAt: ms(2026, 11, 18, 8),
    );

    await pumpPage(tester);

    // The allowlisted summaries DO render...
    expect(find.text('Status: ordered → cancelled'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('Batch expiry corrected'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await settle(tester);
    expect(find.text('Expiry date: 2026-01-01 → 2027-01-01'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('Password reset'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await settle(tester);
    expect(find.text('Password reset'), findsOneWidget);
    // ...but no reason text and no credential material, anywhere
    // the list has been scrolled through.
    expect(find.textContaining('Sentinel'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  test('uncatalogued actions render unfiltered and filter at the '
      'service level, but stay out of the dropdown catalog', () async {
    await seedAdmin();
    await seedAuditRow(
      action: 'prescription.dispensed',
      entityType: 'prescription',
      newValues: '{"invoiceNumber":"INV-1","saleId":"s1","items":[]}',
      createdAt: ms(2026, 11, 18, 8),
    );
    final service = AuditLogService(
      AuditDao(db),
      AuthDao(db),
      AuthorizationService(AuthDao(db)),
    );
    // Service-level filtering by the exact key works...
    final filtered = await service.getEntries(
      'user-admin',
      action: 'prescription.dispensed',
    );
    expect(filtered.totalCount, 1);
    expect(filtered.entries.single.action, 'prescription.dispensed');
    // ...while the viewer's dropdown catalog (protected service
    // constant) still lacks the four Phase F / Feature B / pricing
    // actions — the documented C-5.13 limitation, not fixed here.
    for (final action in [
      'prescription.dispensed',
      'batch.expiry_corrected',
      'medicine.price_overridden',
      'medicine.price_auto_resumed',
    ]) {
      expect(AuditLogService.actionCatalog, isNot(contains(action)));
    }
  });

  // -------------------------------------------------------------------
  // Responsive + Arabic
  // -------------------------------------------------------------------

  testWidgets('no overflow at desktop widths; Arabic renders RTL', (
    tester,
  ) async {
    await seedAdmin();
    await seedAuditRow(
      action: 'database.backup_created',
      actorId: 'system',
      entityType: 'database_backup',
      newValues:
          '{"fileName":"pharmacare-backup-20261118-164431.sqlite",'
          '"sizeBytes":448494}',
      createdAt: ms(2026, 11, 18, 9, 44),
    );
    await seedAuditRow(
      action: 'medicine.price_overridden',
      entityType: 'medicine',
      newValues:
          '{"medicineName":"Amoxicillin","previousPrice":30000,'
          '"newPrice":3000}',
      createdAt: ms(2026, 11, 18, 7, 26),
    );
    await seedAuditRow(
      action: 'medicine.created',
      entityType: 'medicine',
      newValues: '{"name":"mum"}',
      createdAt: ms(2026, 11, 18, 6, 0),
    );

    for (final size in const [
      Size(1440, 900),
      Size(1024, 768),
      Size(768, 600),
      Size(640, 800),
    ]) {
      await pumpPage(tester, size: size);
      expect(
        find.text('Database backup created'),
        findsOneWidget,
        reason: 'backup card renders at $size',
      );
      expect(tester.takeException(), isNull, reason: 'no overflow at $size');
      await disposePage(tester);
    }

    await pumpPage(tester, locale: const Locale('ar'));
    expect(find.text('سجل التدقيق'), findsOneWidget);
    expect(find.text('تم إنشاء دواء'), findsOneWidget);
    expect(find.byIcon(Icons.calendar_month_outlined), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
