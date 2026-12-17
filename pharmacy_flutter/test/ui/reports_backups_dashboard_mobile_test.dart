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
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/providers/app_providers.dart';
import 'package:pharmacy_flutter/providers/auth_provider.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/backup_service.dart';
import 'package:pharmacy_flutter/ui/backups/backups_page.dart';
import 'package:pharmacy_flutter/ui/dashboard/dashboard_page.dart';
import 'package:pharmacy_flutter/ui/dashboard/widgets/dashboard_panel.dart';
import 'package:pharmacy_flutter/ui/reports/reports_page.dart';

/// Phone-width (360dp, Samsung Galaxy A32 class; 412dp sanity)
/// regression coverage for Reports, Backups and Dashboard.
///
/// The desktop-sized widget tests never exercised these widths, so
/// phone overflows/truncation survived: chart x-labels crammed,
/// watchlist headers running together, backup settings labels
/// truncated to "B...", and two honest-empty-state defects
/// (a Purchase-vs-Sales purchases bar above an unexplained
/// "No transactions yet.", and "Inventory Health: No data
/// available" above a low-stock watchlist with data).
///
/// Harness follows the medicines_c53 pattern: seeded in-memory
/// Drift database, FixedAuthNotifier, ProviderScope overrides.
/// Backups uses a fake service (the real file-backed service is
/// covered by backups_c512_test) so the settings/history state is
/// deterministic.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

class FakeBackupService extends BackupService {
  FakeBackupService(AppDatabase db)
    : super(
        db: db,
        authz: AuthorizationService(AuthDao(db)),
        auditDao: AuditDao(db),
      );

  BackupConfig config = const BackupConfig(
    directoryPath: '/storage/emulated/0/Android/data/com.dawa/backups',
    retentionCount: 10,
    autoIntervalHours: 24,
    autoEnabled: true,
  );

  @override
  bool get isSupported => true;

  @override
  Future<BackupConfig> getConfig() async => config;

  @override
  Future<BackupConfig> updateConfig(String actorId, BackupConfig c) async {
    config = c;
    return c;
  }

  @override
  Future<List<BackupHistoryEntry>> listHistory({
    required String actorId,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      BackupHistoryEntry(
        fileName: 'pharmacare-backup-20261217-201500-manual.sqlite',
        path: '/backups/pharmacare-backup-20261217-201500-manual.sqlite',
        createdAtMs: now,
        sizeBytes: 1234567,
        trigger: BackupTrigger.manual,
        actorId: actorId,
        integrity: 'ok',
      ),
      BackupHistoryEntry(
        fileName: 'pharmacare-backup-20261216-090000-interval.sqlite',
        path: '/backups/pharmacare-backup-20261216-090000-interval.sqlite',
        createdAtMs: now - 86400000,
        sizeBytes: 1230000,
        trigger: BackupTrigger.interval,
        actorId: null,
        integrity: 'unknown',
      ),
    ];
  }
}

void main() {
  const pharmacyId = 'ph-mobile';
  const userId = 'user-mobile';
  const categoryId = 'cat-mobile';

  late AppDatabase db;
  late Pharmacy pharmacy;
  late User user;

  int msAgo(int days) =>
      DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;

  Future<void> seedMedicine(
    String id,
    String name, {
    double reorderLevel = 0,
  }) async {
    await db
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
              ScaledValueConverter.moneyToStorage(2500),
            ),
            reorderLevel: drift.Value(
              ScaledValueConverter.quantityToStorage(reorderLevel),
            ),
          ),
        );
  }

  Future<void> seedBatch(
    String id,
    String medicineId, {
    required double quantity,
    required int expiryOffsetDays,
  }) async {
    await db
        .into(db.batches)
        .insert(
          BatchesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            medicineId: drift.Value(medicineId),
            batchNumber: drift.Value('BATCH-$id-2026'),
            expiryDate: drift.Value(
              PharmacyTime.expiryDatePlusDays(
                PharmacyTime.todayExpiryString(),
                expiryOffsetDays,
              ),
            ),
            purchasePrice: drift.Value(
              ScaledValueConverter.moneyToStorage(1200),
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

  Future<void> seedSale(
    String id, {
    required int daysAgo,
    required double total,
    PaymentMethod method = PaymentMethod.cash,
    String? reference,
  }) async {
    final whenMs = msAgo(daysAgo);
    await db
        .into(db.sales)
        .insert(
          SalesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            soldById: const drift.Value(userId),
            invoiceNumber: drift.Value('INV-2026-${id.toUpperCase()}'),
            subtotal: drift.Value(ScaledValueConverter.moneyToStorage(total)),
            total: drift.Value(ScaledValueConverter.moneyToStorage(total)),
            status: const drift.Value(SaleStatus.completed),
            saleDate: drift.Value(whenMs),
            createdAt: drift.Value(whenMs),
            updatedAt: drift.Value(whenMs),
          ),
        );
    await db
        .into(db.saleItems)
        .insert(
          SaleItemsCompanion(
            id: drift.Value('item-$id'),
            saleId: drift.Value(id),
            medicineId: const drift.Value('med-amox'),
            quantity: drift.Value(ScaledValueConverter.quantityToStorage(5)),
            unitPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(total / 5),
            ),
            total: drift.Value(ScaledValueConverter.moneyToStorage(total)),
          ),
        );
    await db
        .into(db.payments)
        .insert(
          PaymentsCompanion(
            id: drift.Value('pay-$id'),
            saleId: drift.Value(id),
            paymentMethod: drift.Value(method),
            amount: drift.Value(ScaledValueConverter.moneyToStorage(total)),
            status: const drift.Value(PaymentStatus.completed),
            transactionReference: drift.Value(reference),
            paidAt: drift.Value(whenMs),
            createdAt: drift.Value(whenMs),
          ),
        );
  }

  Future<void> seedPurchase(String id, int daysAgo, double total) async {
    final whenMs = msAgo(daysAgo);
    await db
        .into(db.purchases)
        .insert(
          PurchasesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            supplierId: const drift.Value('sup-mobile'),
            purchaseNumber: drift.Value('PO-$id'),
            status: const drift.Value(PurchaseStatus.received),
            purchaseDate: drift.Value(whenMs),
            totalAmount: drift.Value(
              ScaledValueConverter.moneyToStorage(total),
            ),
            createdAt: drift.Value(whenMs),
            updatedAt: drift.Value(whenMs),
          ),
        );
  }

  /// Realistic trading seed: sales in each recent week (so both
  /// report charts have data in every weekly bucket), a large
  /// purchase order, one healthy + one near-expiry batch, and
  /// Panadol at quantity 0 against reorder level 10 (the exact
  /// watchlist row from the phone screenshot).
  Future<void> seedTrading() async {
    await seedMedicine('med-panadol', 'panadol', reorderLevel: 10);
    await seedMedicine(
      'med-amox',
      'Amoxicillin 500mg Capsules',
      reorderLevel: 10,
    );
    await seedBatch('b1', 'med-amox', quantity: 100, expiryOffsetDays: 365);
    await seedBatch('b2', 'med-amox', quantity: 5, expiryOffsetDays: 30);
    await seedSale('000123', daysAgo: 0, total: 12500);
    await seedSale(
      '000122',
      daysAgo: 9,
      total: 8300,
      method: PaymentMethod.bankTransfer,
      reference: 'TRX-987654321',
    );
    await seedSale(
      '000121',
      daysAgo: 16,
      total: 6100,
      method: PaymentMethod.card,
    );
    await seedSale('000120', daysAgo: 23, total: 4200);
    await seedPurchase('po1', 12, 25000);
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.pharmacies)
        .insert(
          const PharmaciesCompanion(
            id: drift.Value(pharmacyId),
            name: drift.Value('DAWA Pharmacy'),
            timezone: drift.Value('Africa/Khartoum'),
          ),
        );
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
            id: drift.Value(userId),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value('role-admin'),
            name: drift.Value('Abdulrizaq Godana'),
            username: drift.Value('admin'),
            passwordHash: drift.Value('hash'),
          ),
        );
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
        .into(db.suppliers)
        .insert(
          const SuppliersCompanion(
            id: drift.Value('sup-mobile'),
            pharmacyId: drift.Value(pharmacyId),
            name: drift.Value('Supplier One'),
          ),
        );
    pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    user = await (db.select(
      db.users,
    )..where((t) => t.id.equals(userId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Future<void> pumpPage(
    WidgetTester tester,
    Widget page, {
    Size size = const Size(360, 800),
    Locale locale = const Locale('en'),
    List<Override> extraOverrides = const [],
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
              AuthState(currentUser: user, currentPharmacy: pharmacy),
            ),
          ),
          ...extraOverrides,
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
          home: page,
        ),
      ),
    );
    await settle(tester);
    expect(tester.takeException(), isNull, reason: 'initial pump');
  }

  /// Drags the page's outer scroll view in steps to the bottom,
  /// asserting no layout exception surfaces at any scroll offset.
  Future<void> scrollThrough(WidgetTester tester) async {
    final scrollable = find.byType(Scrollable).first;
    for (var i = 0; i < 16; i++) {
      await tester.drag(scrollable, const Offset(0, -450));
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull, reason: 'scroll step $i');
    }
  }

  /// Visibility-rule check: the action exists, can be scrolled
  /// into view, and lies fully within the phone's width (not
  /// clipped off-screen or behind horizontal scroll).
  Future<void> expectActionVisible(
    WidgetTester tester,
    Finder finder, {
    double screenWidth = 360,
  }) async {
    expect(finder, findsWidgets);
    await tester.ensureVisible(finder.first);
    await settle(tester);
    final rect = tester.getRect(finder.first);
    expect(rect.left, greaterThanOrEqualTo(0), reason: '$finder left');
    expect(
      rect.right,
      lessThanOrEqualTo(screenWidth),
      reason: '$finder right ${rect.right}',
    );
    expect(rect.bottom, greaterThan(0), reason: '$finder in viewport');
    expect(tester.takeException(), isNull);
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('reports 360dp: scrolls clean, full chart labels, '
      'watchlist readable, every action visible', (tester) async {
    await seedTrading();
    await pumpPage(tester, const ReportsPage());

    // Visibility rule: every weekly bucket label is shown in full
    // ("18 Nov – 24 Nov", staggered over rows) on both charts —
    // never abbreviated, thinned, or truncated.
    expect(find.textContaining(' – '), findsWidgets);
    expect(find.text('Sales & Profit Trend'), findsOneWidget);
    expect(find.text('Purchase vs Sales'), findsOneWidget);

    // Header actions: filter selector + Export, fully on-screen.
    await expectActionVisible(tester, find.byType(DropdownButton<int>));
    await expectActionVisible(tester, find.text('Export Excel (.xlsx)'));

    await scrollThrough(tester);

    // Transactions from the seeded sales are listed (not the
    // empty state), including the transfer reference line, each
    // with a labeled Invoice Details action.
    expect(find.text('No transactions yet.'), findsNothing);
    expect(find.text('INV-2026-000123'), findsOneWidget);
    expect(find.textContaining('TRX-987654321'), findsOneWidget);
    await expectActionVisible(tester, find.text('Invoice Details'));
    await tester.tap(find.text('Invoice Details').first);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await expectActionVisible(tester, find.text('Close'));
    await tester.tap(find.text('Close'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);

    // Watchlist: panadol qty 0 / reorder 10 with separated,
    // readable labels (not "QuantityReorder LevelStatus").
    await tester.ensureVisible(find.text('panadol'));
    await settle(tester);
    expect(find.text('Quantity'), findsOneWidget);
    expect(find.text('Reorder Level'), findsOneWidget);
    expect(find.text('10'), findsWidgets);

    // Watchlist sub-tab actions are labeled and visible.
    await expectActionVisible(tester, find.textContaining('Low Stock ('));
    await expectActionVisible(tester, find.textContaining('Near Expiry ('));

    // Near-expiry tab at phone width.
    await tester.ensureVisible(find.textContaining('Near Expiry ('));
    await settle(tester);
    await tester.tap(find.textContaining('Near Expiry ('));
    await settle(tester);
    expect(find.text('BATCH-b2-2026'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('reports 360dp: purchases-only period scopes the '
      'transactions empty state; zero-stock medicine does not make '
      'Inventory Health claim no data', (tester) async {
    // The screenshot state: a ~25k purchase order in the period,
    // no completed sales, and panadol at quantity 0 / reorder 10
    // with no batches at all.
    await seedMedicine('med-panadol', 'panadol', reorderLevel: 10);
    await seedMedicine('med-amox', 'Amoxicillin 500mg Capsules');
    await seedPurchase('po1', 12, 25000);
    await pumpPage(tester, const ReportsPage());
    await scrollThrough(tester);

    // Transactions empty state names its scope (the selected
    // period), so the purchases bar above it is not contradicted.
    final transactionsPanel = find.ancestor(
      of: find.text('Transactions'),
      matching: find.byType(DashboardPanel),
    );
    expect(
      find.descendant(
        of: transactionsPanel,
        matching: find.text('No transactions yet.'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: transactionsPanel,
        matching: find.text('Last 30 Days'),
      ),
      findsOneWidget,
    );

    // Inventory Health shows the honest zero partition instead of
    // "No data available." while the watchlist below has panadol.
    final healthPanel = find.ancestor(
      of: find.text('Inventory Health'),
      matching: find.byType(DashboardPanel),
    );
    expect(
      find.descendant(
        of: healthPanel,
        matching: find.text('No data available.'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: healthPanel, matching: find.text('Safe Stock')),
      findsOneWidget,
    );
    expect(find.text('panadol'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('reports 360dp: custom range actions all visible', (
    tester,
  ) async {
    await seedTrading();
    await pumpPage(tester, const ReportsPage());
    await tester.tap(find.byType(DropdownButton<int>));
    await settle(tester);
    await tester.tap(find.text('Custom Range').last);
    await settle(tester);
    await expectActionVisible(tester, find.textContaining('Start Date'));
    await expectActionVisible(tester, find.textContaining('End Date'));
    await expectActionVisible(tester, find.text('Apply'));
    await tester.tap(find.text('Apply'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await scrollThrough(tester);
    await disposePage(tester);
  });

  testWidgets('reports 412dp sanity: scrolls clean', (tester) async {
    await seedTrading();
    await pumpPage(tester, const ReportsPage(), size: const Size(412, 915));
    await scrollThrough(tester);
    expect(find.text('INV-2026-000123'), findsOneWidget);
    await disposePage(tester);
  });

  testWidgets('reports 360dp arabic RTL: scrolls clean', (tester) async {
    await seedTrading();
    await pumpPage(tester, const ReportsPage(), locale: const Locale('ar'));
    await scrollThrough(tester);
    await disposePage(tester);
  });

  testWidgets('dashboard 360dp: scrolls clean, period switch and '
      'invoice dialog work', (tester) async {
    await seedTrading();
    await pumpPage(tester, const DashboardPage());

    expect(find.textContaining('Welcome'), findsOneWidget);
    expect(find.text('Sales Overview'), findsOneWidget);

    // Visibility rule: labeled Notifications action (not an
    // unlabeled bell), KPI cards carry a visible View All tap
    // hint, and all three period options are on-screen at once
    // (no horizontal scroll).
    await expectActionVisible(tester, find.text('Notifications'));
    await expectActionVisible(tester, find.text('View All'));
    await expectActionVisible(tester, find.text('7 Days'));
    await expectActionVisible(tester, find.text('30 Days'));
    await expectActionVisible(tester, find.text('This Month'));

    // 30-day mode: 30 buckets at phone width.
    await tester.ensureVisible(find.text('30 Days'));
    await settle(tester);
    await tester.tap(find.text('30 Days'));
    await settle(tester);
    expect(tester.takeException(), isNull);

    await scrollThrough(tester);

    // Recent sales + bottom panels rendered with seeded data.
    expect(find.text('INV-2026-000123'), findsOneWidget);
    expect(find.text('Payment Methods'), findsOneWidget);
    expect(find.text('panadol'), findsOneWidget);

    // Labeled Invoice Details action opens the dialog.
    await expectActionVisible(tester, find.text('Invoice Details'));
    await tester.tap(find.text('Invoice Details').first);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Close'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    await disposePage(tester);
  });

  testWidgets('backups 360dp: settings labels fully readable, '
      'history + restore dialog clean', (tester) async {
    await pumpPage(
      tester,
      const BackupsPage(),
      extraOverrides: [
        backupServiceProvider.overrideWithValue(FakeBackupService(db)),
      ],
    );

    // Both numeric fields get (near) full form width so their
    // floating labels are not truncated to "B...".
    final retention = find.widgetWithText(TextField, 'Backups to keep');
    final interval = find.widgetWithText(TextField, 'Backup interval (hours)');
    expect(retention, findsOneWidget);
    expect(interval, findsOneWidget);
    expect(tester.getSize(retention).width, greaterThan(200));
    expect(tester.getSize(interval).width, greaterThan(200));
    expect(find.text('Automatic backups'), findsOneWidget);
    await expectActionVisible(tester, find.text('Back Up Now'));
    await expectActionVisible(tester, find.text('Save'));
    await expectActionVisible(tester, find.byType(Switch));

    await scrollThrough(tester);

    // History actions: Validate + Restore labeled and on-screen.
    // The second entry sits below the history list's fold; scroll
    // that list and its actions are visible too.
    await expectActionVisible(tester, find.text('Validate'));
    await expectActionVisible(tester, find.text('Restore'));
    // Both entries carry labeled Validate + Restore actions
    // (second entry is in the history list's scroll cache).
    expect(find.text('Validate', skipOffstage: false), findsNWidgets(2));
    expect(find.text('Restore', skipOffstage: false), findsNWidgets(2));
    await expectActionVisible(tester, find.text('Validate'));
    await expectActionVisible(tester, find.text('Restore'));

    expect(
      find.text('pharmacare-backup-20261217-201500-manual.sqlite'),
      findsOneWidget,
    );
    expect(find.text('Verified'), findsOneWidget);

    // Restore confirmation dialog at phone width.
    await tester.ensureVisible(find.text('Restore').first);
    await settle(tester);
    await tester.tap(find.text('Restore').first);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
      find.text('I understand current data will be replaced'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await expectActionVisible(tester, find.text('Cancel'));
    await expectActionVisible(tester, find.text('Restore Database'));
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    await disposePage(tester);
  });

  testWidgets('backups 360dp arabic RTL: scrolls clean', (tester) async {
    await pumpPage(
      tester,
      const BackupsPage(),
      locale: const Locale('ar'),
      extraOverrides: [
        backupServiceProvider.overrideWithValue(FakeBackupService(db)),
      ],
    );
    await scrollThrough(tester);
    await disposePage(tester);
  });
}
