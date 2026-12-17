import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:excel/excel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/storage_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/report_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/export_service.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';
import '../support/sales_pin_test_helper.dart';

/// Content-level tests for Phase E2 / finding B-2: the Excel export's
/// detail sheet and summary sheet must describe the SAME population —
/// completed sales only, matching ReportDao's financial core.
void main() {
  late AppDatabase db;
  late AuthDao authDao;
  late SaleDao saleDao;
  late ReportDao reportDao;
  late SaleService saleService;
  late ExportService exportService;

  final pharmacyId = UuidGenerator.v4();
  final adminUserId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();

  const voidedInvoice = 'INV-VOIDED-E2';
  const refundedInvoice = 'INV-REFUNDED-E2';

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    authDao = AuthDao(db);
    saleDao = SaleDao(db);
    reportDao = ReportDao(db);
    final batchDao = BatchDao(db);
    saleService = SaleService(db, saleDao, batchDao, InventoryDao(db));
    exportService = ExportService(AuthorizationService(authDao));

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Export Test Pharmacy'),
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

    // Feature D: the selling user authorizes sales with a PIN.
    await SalesPinTestHelper.setPin(db, adminUserId);
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion(
            id: drift.Value(categoryId),
            pharmacyId: drift.Value(pharmacyId),
            name: const drift.Value('General'),
          ),
        );
    await db
        .into(db.medicines)
        .insert(
          MedicinesCompanion(
            id: drift.Value(medicineId),
            pharmacyId: drift.Value(pharmacyId),
            categoryId: drift.Value(categoryId),
            name: const drift.Value('Paracetamol 500mg'),
            dosageForm: const drift.Value('Tablet'),
            baseUnit: const drift.Value('Strip'),
            sellingPrice: drift.Value(
              ScaledValueConverter.moneyToStorage(100.0),
            ),
          ),
        );
    await batchDao.insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: const drift.Value('BATCH-E2'),
        expiryDate: drift.Value(
          dateToExpiryString(DateTime.now().add(const Duration(days: 90))),
        ),
        purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(70.0)),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(1000),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(1000),
        ),
      ),
    );
  });

  tearDown(() async {
    await db.close();
  });

  Future<SaleWithDetails> completedSale(double quantity) {
    final total = quantity * 100.0;
    return saleService.createSale(
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      items: [
        SaleCartItemInput(
          medicineId: medicineId,
          medicineName: 'Paracetamol 500mg',
          quantity: quantity,
          unitPrice: 100.0,
        ),
      ],
      payment: SalePaymentInput(method: PaymentMethod.cash, amount: total),
    );
  }

  /// SaleService cannot create non-completed sales (no refund/void
  /// flow exists), so those rows are inserted directly — with
  /// distinctive invoices and totals that must never leak into the
  /// workbook.
  Future<void> insertNonCompletedSale({
    required String invoice,
    required SaleStatus status,
    required double total,
  }) async {
    await db
        .into(db.sales)
        .insert(
          SalesCompanion(
            id: drift.Value(UuidGenerator.v4()),
            pharmacyId: drift.Value(pharmacyId),
            soldById: drift.Value(adminUserId),
            invoiceNumber: drift.Value(invoice),
            subtotal: drift.Value(ScaledValueConverter.moneyToStorage(total)),
            total: drift.Value(ScaledValueConverter.moneyToStorage(total)),
            status: drift.Value(status),
            saleDate: drift.Value(nowMs()),
          ),
        );
  }

  Object? cellValue(Data? cell) {
    final v = cell?.value;
    return switch (v) {
      // excel 4.x wraps text in a rich-text TextSpan; toString() of a
      // TextCellValue yields the plain text.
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

  int columnOf(List<Object?> headerRow, String header) {
    final idx = headerRow.indexOf(header);
    expect(idx, isNonNegative, reason: 'column "$header" must exist');
    return idx;
  }

  Object? summaryValue(List<List<Object?>> rows, String metric) {
    for (final row in rows) {
      if (row.isNotEmpty && row[0] == metric) return row[1];
    }
    fail('summary metric "$metric" not found');
  }

  Future<Excel> exportWorkbook({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final summary = await reportDao.getFinancialSummary(
      pharmacyId,
      startDate: startDate,
      endDate: endDate,
    );
    final topSelling = await reportDao.getTopSellingMedicines(
      pharmacyId,
      startDate: startDate,
      endDate: endDate,
    );
    // Mirrors the reports page fetch after the E2 fix: the export
    // population is completed sales only.
    final sales = await saleDao.getAll(
      pharmacyId,
      startDate: startDate,
      endDate: endDate,
      status: SaleStatus.completed,
    );
    final bytes = await exportService.generateSalesReportExcel(
      summary: summary,
      topSelling: topSelling,
      sales: sales,
      requestedById: adminUserId,
      // Phase E6: exports take the active localization; this suite
      // asserts the English content (Arabic content is covered by
      // export_localization_test.dart).
      loc: AppLocalizations(const Locale('en')),
    );
    return Excel.decodeBytes(bytes);
  }

  test(
    'detail and summary describe the completed population only',
    () async {
      final s1 = await completedSale(2); // 200
      final s2 = await completedSale(3); // 300
      await insertNonCompletedSale(
        invoice: voidedInvoice,
        status: SaleStatus.voided,
        total: 999,
      );
      await insertNonCompletedSale(
        invoice: refundedInvoice,
        status: SaleStatus.refunded,
        total: 888,
      );

      final workbook = await exportWorkbook();

      final detailRows = sheetRows(workbook, 'Sales Detail');
      final header = detailRows.first;
      // Phase E6 disclosed change: the Invoice column header is now
      // the localized invoiceNo label ('Invoice No.' in English).
      final invCol = columnOf(header, 'Invoice No.');
      final totalCol = columnOf(header, 'Total');
      final statusCol = columnOf(header, 'Status');
      final dataRows = detailRows.skip(1).toList();

      // 1. Only the two completed sales appear; non-completed absent.
      expect(dataRows.length, 2);
      final invoices = dataRows.map((r) => r[invCol]).toSet();
      expect(invoices, {s1.sale.invoiceNumber, s2.sale.invoiceNumber});
      expect(invoices, isNot(contains(voidedInvoice)));
      expect(invoices, isNot(contains(refundedInvoice)));

      // 2. Summary transaction count matches the completed count.
      final summaryRows = sheetRows(workbook, 'Sales Summary');
      expect(summaryValue(summaryRows, 'Total Transactions'), 2);

      // 3. Detail totals reconcile with the summary's Net Sales.
      final detailTotal = dataRows.fold<double>(
        0,
        (sum, r) => sum + (r[totalCol] as num).toDouble(),
      );
      final netSales = (summaryValue(summaryRows, 'Net Sales') as num)
          .toDouble();
      expect(detailTotal, closeTo(500.0, 0.001));
      expect(netSales, closeTo(500.0, 0.001));
      expect(detailTotal, closeTo(netSales, 0.001));

      // 4. Every detail row carries its true (completed) status —
      // Phase E6 disclosed change: rendered as the localized status
      // label ('Completed' in English), not the raw enum name.
      for (final row in dataRows) {
        expect(row[statusCol], 'Completed');
      }
    },
  );

  test('empty completed population exports zeroed, row-less detail', () async {
    await insertNonCompletedSale(
      invoice: voidedInvoice,
      status: SaleStatus.voided,
      total: 999,
    );
    await insertNonCompletedSale(
      invoice: refundedInvoice,
      status: SaleStatus.refunded,
      total: 888,
    );

    final workbook = await exportWorkbook();

    final detailRows = sheetRows(workbook, 'Sales Detail');
    expect(detailRows.length, 1, reason: 'header row only, no data rows');

    final summaryRows = sheetRows(workbook, 'Sales Summary');
    expect(summaryValue(summaryRows, 'Total Transactions'), 0);
    expect(
      (summaryValue(summaryRows, 'Net Sales') as num).toDouble(),
      0.0,
    );
  });

  test('date range excludes out-of-range sales from BOTH sheets', () async {
    final inRange = await completedSale(1); // 100, today
    final outOfRange = await completedSale(2); // 200, moved to the past
    final pastMs = DateTime.now()
        .subtract(const Duration(days: 40))
        .millisecondsSinceEpoch;
    await (db.update(db.sales)
          ..where((tbl) => tbl.id.equals(outOfRange.sale.id)))
        .write(SalesCompanion(saleDate: drift.Value(pastMs)));

    final start = DateTime.now().subtract(const Duration(days: 7));
    final end = DateTime.now().add(const Duration(days: 1));
    final workbook = await exportWorkbook(startDate: start, endDate: end);

    final detailRows = sheetRows(workbook, 'Sales Detail');
    final invCol = columnOf(detailRows.first, 'Invoice No.');
    final dataRows = detailRows.skip(1).toList();
    expect(dataRows.length, 1);
    expect(dataRows.single[invCol], inRange.sale.invoiceNumber);

    final summaryRows = sheetRows(workbook, 'Sales Summary');
    expect(summaryValue(summaryRows, 'Total Transactions'), 1);
    expect(
      (summaryValue(summaryRows, 'Net Sales') as num).toDouble(),
      closeTo(100.0, 0.001),
    );
  });

  test('export remains permission-gated: unknown actor is rejected', () async {
    final summary = await reportDao.getFinancialSummary(pharmacyId);
    await expectLater(
      exportService.generateSalesReportExcel(
        summary: summary,
        topSelling: const [],
        sales: const [],
        requestedById: 'no-such-user',
        loc: AppLocalizations(const Locale('en')),
      ),
      throwsA(isA<AuthorizationException>()),
    );
  });
}
