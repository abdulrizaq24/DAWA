import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:excel/excel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/report_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/export_service.dart';

/// Phase E7 workbook-section coverage (findings B-4 / B-5 / C-8):
/// the OPTIONAL sections of generateSalesReportExcel decoded from
/// real bytes — the payment-method block lands in the Summary sheet,
/// the stock/expiry sheets exist with localized content, and a call
/// WITHOUT the optional params produces the pre-E7 structure (no
/// block, no extra sheets), which is what keeps the E2/E6 callers'
/// contract intact.
void main() {
  late AppDatabase db;
  late ExportService exportService;

  final pharmacyId = UuidGenerator.v4();
  final adminUserId = UuidGenerator.v4();

  const summary = SalesFinancialSummary(
    grossSales: 500,
    totalDiscount: 0,
    totalTax: 0,
    netSales: 500,
    totalCogs: 200,
    grossProfit: 300,
    grossMarginPercentage: 60,
    totalTransactions: 2,
  );

  const paymentSummaries = [
    PaymentMethodSummary(
      method: PaymentMethod.cash,
      totalAmount: 300,
      transactionCount: 1,
    ),
    PaymentMethodSummary(
      method: PaymentMethod.card,
      totalAmount: 200,
      transactionCount: 1,
    ),
  ];

  const stockRows = [
    StockReportRow(
      medicineId: 'm1',
      medicineName: 'Med One',
      categoryName: 'General',
      usableQuantity: 3,
      physicalQuantity: 8,
      reorderLevel: 4,
      isLowStock: true,
    ),
    StockReportRow(
      medicineId: 'm2',
      medicineName: 'Med Two',
      categoryName: 'General',
      usableQuantity: 50,
      physicalQuantity: 50,
      reorderLevel: 4,
      isLowStock: false,
    ),
  ];

  final expiryRows = [
    ExpiryReportRow(
      medicineId: 'm1',
      medicineName: 'Med One',
      batchNumber: 'B-9',
      expiryDate: PharmacyTime.expiryDatePlusDays(
        PharmacyTime.todayExpiryString(),
        -1,
      ),
      quantity: 1.5,
      classification: BatchExpiryClass.expired,
    ),
    ExpiryReportRow(
      medicineId: 'm2',
      medicineName: 'Med Two',
      batchNumber: 'B-10',
      expiryDate: PharmacyTime.expiryDatePlusDays(
        PharmacyTime.todayExpiryString(),
        365,
      ),
      quantity: 50,
      classification: BatchExpiryClass.healthy,
    ),
  ];

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final authDao = AuthDao(db);
    exportService = ExportService(AuthorizationService(authDao));
    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('E7 Sections Pharmacy'),
      ),
    );
    final adminRole = await authDao.insertRole(
      RolesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        name: const drift.Value(RoleName.admin),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(adminUserId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(adminRole.id),
        name: const drift.Value('Admin'),
        username: const drift.Value('admin'),
        passwordHash: const drift.Value('hash'),
      ),
    );
  });

  tearDown(() async {
    await db.close();
  });

  Object? cellValue(Data? cell) {
    final v = cell?.value;
    return switch (v) {
      TextCellValue t => t.toString(),
      IntCellValue i => i.value,
      DoubleCellValue d => d.value,
      _ => null,
    };
  }

  List<List<Object?>> sheetRows(Excel excel, String sheetName) {
    final sheet = excel.tables[sheetName];
    expect(sheet, isNotNull, reason: 'sheet "$sheetName" must exist');
    return sheet!.rows
        .map((row) => row.map(cellValue).toList())
        .where((row) => row.any((c) => c != null))
        .toList();
  }

  List<Object?> rowStartingWith(List<List<Object?>> rows, Object first) {
    return rows.firstWhere(
      (r) => r.isNotEmpty && r[0] == first,
      orElse: () => fail('no row starting with "$first"'),
    );
  }

  Future<Excel> build({
    required AppLocalizations loc,
    bool withSections = true,
  }) async {
    final bytes = await exportService.generateSalesReportExcel(
      summary: summary,
      topSelling: const [],
      sales: const [],
      requestedById: adminUserId,
      loc: loc,
      paymentSummaries: withSections ? paymentSummaries : null,
      stockRows: withSections ? stockRows : null,
      expiryRows: withSections ? expiryRows : null,
      expiredStockValue: withSections ? 12.5 : null,
    );
    return Excel.decodeBytes(bytes);
  }

  test('with sections: payment block + stock/expiry sheets (EN)', () async {
    final workbook = await build(loc: AppLocalizations(const Locale('en')));

    // Payment block inside the Summary sheet.
    final summaryRows = sheetRows(workbook, 'Sales Summary');
    expect(
      summaryRows.any((r) => r.contains('Payment Methods')),
      isTrue,
      reason: 'payment block heading present',
    );
    final cashRow = rowStartingWith(summaryRows, 'Cash');
    expect(cashRow[1], 1); // transaction count
    expect((cashRow[2] as num).toDouble(), 300.0);
    // Σ methods reconciles with the summary net sales on this seed.
    final cardRow = summaryRows.firstWhere(
      (r) => r.length > 2 && r[2] == 200.0,
      orElse: () => fail('card payment row not found'),
    );
    expect(cardRow[1], 1);

    // Stock sheet: usable/physical kept apart, low stock labelled.
    final stock = sheetRows(workbook, 'Stock Report');
    expect(stock.first[0], 'Stock Report');
    final header = stock.firstWhere((r) => r.contains('Usable Stock'));
    expect(header, contains('Physical Stock'));
    final medOne = rowStartingWith(stock, 'Med One');
    expect((medOne[2] as num).toDouble(), 3.0); // usable
    expect((medOne[3] as num).toDouble(), 8.0); // physical
    expect(medOne[5], 'Low Stock');
    final medTwo = rowStartingWith(stock, 'Med Two');
    expect(medTwo[5], isNot('Low Stock'));

    // Expiry sheet: valuation header row + classified batches.
    final expiry = sheetRows(workbook, 'Expiry Report');
    expect(expiry.first[0], 'Expiry Report');
    final valueRow = rowStartingWith(expiry, 'Expired Stock Value');
    expect((valueRow[1] as num).toDouble(), 12.5);
    final b9 = rowStartingWith(expiry, 'Med One');
    expect(b9[1], 'B-9');
    expect(b9[4], 'Expired');
    final b10 = expiry.firstWhere(
      (r) => r.length > 1 && r[1] == 'B-10',
      orElse: () => fail('B-10 row not found'),
    );
    expect(b10[4], 'Usable');
  });

  test('without sections: pre-E7 workbook structure is unchanged', () async {
    final workbook = await build(
      loc: AppLocalizations(const Locale('en')),
      withSections: false,
    );
    expect(workbook.tables.containsKey('Stock Report'), isFalse);
    expect(workbook.tables.containsKey('Expiry Report'), isFalse);
    final summaryRows = sheetRows(workbook, 'Sales Summary');
    expect(
      summaryRows.any((r) => r.contains('Payment Methods')),
      isFalse,
    );
    // The pre-E7 sheets still exist and carry the summary figures.
    expect(
      (rowStartingWith(summaryRows, 'Net Sales')[1] as num).toDouble(),
      500.0,
    );
    expect(workbook.tables.containsKey('Sales Detail'), isTrue);
  });

  test('with sections: Arabic headings and statuses (AR)', () async {
    final workbook = await build(loc: AppLocalizations(const Locale('ar')));
    final summaryRows = sheetRows(workbook, 'Sales Summary');
    expect(summaryRows.any((r) => r.contains('طرق الدفع')), isTrue);
    final stock = sheetRows(workbook, 'Stock Report');
    expect(stock.first[0], 'تقرير المخزون');
    final expiry = sheetRows(workbook, 'Expiry Report');
    final b9 = rowStartingWith(expiry, 'Med One');
    expect(b9[4], 'منتهية الصلاحية');
  });
}
