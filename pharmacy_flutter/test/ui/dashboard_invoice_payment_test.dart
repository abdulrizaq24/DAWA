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
import 'package:pharmacy_flutter/ui/dashboard/dashboard_page.dart';

/// C-8 (Feature 3C): the Dashboard's existing invoice dialog (opened
/// by tapping a Recent Transaction) now also shows how the invoice
/// was paid — one Payment Method line per payment record, plus the
/// Transfer Reference Code line ONLY for a bank transfer that
/// carries one. Harness mirrors dashboard_c51_test.dart.
class FixedAuthNotifier extends AuthNotifier {
  FixedAuthNotifier(super._ref, AuthState fixedState) {
    state = fixedState;
  }

  @override
  Future<void> initialize() async {}
}

void main() {
  const pharmacyId = 'ph-inv';
  late AppDatabase db;

  Future<void> seedSale(String id, {required String invoice}) async {
    final ms = DateTime.now().millisecondsSinceEpoch;
    await db
        .into(db.sales)
        .insert(
          SalesCompanion(
            id: drift.Value(id),
            pharmacyId: const drift.Value(pharmacyId),
            soldById: const drift.Value('user-admin'),
            invoiceNumber: drift.Value(invoice),
            subtotal: const drift.Value(10000),
            total: const drift.Value(10000),
            status: const drift.Value(SaleStatus.completed),
            saleDate: drift.Value(ms),
            createdAt: drift.Value(ms),
            updatedAt: drift.Value(ms),
          ),
        );
  }

  Future<void> seedPayment(
    String id,
    String saleId, {
    required PaymentMethod method,
    String? reference,
  }) async {
    await db
        .into(db.payments)
        .insert(
          PaymentsCompanion(
            id: drift.Value(id),
            saleId: drift.Value(saleId),
            paymentMethod: drift.Value(method),
            amount: const drift.Value(10000),
            status: const drift.Value(PaymentStatus.completed),
            transactionReference: drift.Value(reference),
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
            name: drift.Value('Invoice Pharmacy'),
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
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<void> pumpDashboard(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    final user = await (db.select(
      db.users,
    )..where((t) => t.id.equals('user-admin'))).getSingle();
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
          home: DashboardPage(),
        ),
      ),
    );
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

  testWidgets(
    'invoice dialog shows payment method and transfer reference',
    (tester) async {
      await seedSale('sale-1', invoice: 'INV-D1');
      await seedPayment(
        'pay-1',
        'sale-1',
        method: PaymentMethod.bankTransfer,
        reference: 'TRX-847219',
      );
      await pumpDashboard(tester);

      await tester.tap(find.text('INV-D1'));
      await tester.pumpAndSettle();

      expect(find.text('Payment Method: Bank Transfer'), findsOneWidget);
      expect(
        find.text('Transfer Reference Code: TRX-847219'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await disposePage(tester);
    },
  );

  testWidgets('cash invoice dialog shows no transfer reference', (
    tester,
  ) async {
    await seedSale('sale-2', invoice: 'INV-D2');
    await seedPayment('pay-2', 'sale-2', method: PaymentMethod.cash);
    await pumpDashboard(tester);

    await tester.tap(find.text('INV-D2'));
    await tester.pumpAndSettle();

    expect(find.text('Payment Method: Cash'), findsOneWidget);
    expect(find.textContaining('Transfer Reference'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });
}
