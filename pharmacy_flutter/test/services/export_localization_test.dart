import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:excel/excel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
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

/// Phase E6 (findings B-7/E-6): exported artifacts follow the active
/// application locale. The workbook's title, metric labels, section
/// and column headers, and status values are localized; the figures
/// and the completed-only population are identical across locales
/// (the E2 reconciliation expectations hold in both). The receipt
/// PDF generates under both locales with localized labels.
void main() {
  // Phase E7: the Arabic receipt path loads the bundled Amiri font
  // through rootBundle, which needs the test binding initialized
  // (the E6 version of this suite never touched an asset).
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late SaleDao saleDao;
  late ReportDao reportDao;
  late SaleService saleService;
  late ExportService exportService;

  final pharmacyId = UuidGenerator.v4();
  final adminUserId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();

  final en = AppLocalizations(const Locale('en'));
  final ar = AppLocalizations(const Locale('ar'));

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final authDao = AuthDao(db);
    saleDao = SaleDao(db);
    reportDao = ReportDao(db);
    final batchDao = BatchDao(db);
    saleService = SaleService(db, saleDao, batchDao, InventoryDao(db));
    exportService = ExportService(AuthorizationService(authDao));

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Export Locale Pharmacy'),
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
        batchNumber: const drift.Value('BATCH-E6'),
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

  Future<SaleWithDetails> completedSale() {
    // 5 x 100 = 500 gross, 50 item discount -> 450 net.
    return saleService.createSale(
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      items: [
        SaleCartItemInput(
          medicineId: medicineId,
          medicineName: 'Paracetamol 500mg',
          quantity: 5,
          unitPrice: 100.0,
          discount: 50.0,
        ),
      ],
      payment: SalePaymentInput(method: PaymentMethod.cash, amount: 450.0),
    );
  }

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

  Future<Excel> workbookFor(AppLocalizations loc) async {
    final summary = await reportDao.getFinancialSummary(pharmacyId);
    final topSelling = await reportDao.getTopSellingMedicines(pharmacyId);
    final sales = await saleDao.getAll(
      pharmacyId,
      status: SaleStatus.completed,
    );
    final bytes = await exportService.generateSalesReportExcel(
      summary: summary,
      topSelling: topSelling,
      sales: sales,
      requestedById: adminUserId,
      loc: loc,
    );
    return Excel.decodeBytes(bytes);
  }

  Object? summaryValue(List<List<Object?>> rows, String metric) {
    for (final row in rows) {
      if (row.isNotEmpty && row[0] == metric) return row[1];
    }
    fail('summary metric "$metric" not found');
  }

  test('workbook headers, labels and statuses follow the locale', () async {
    await completedSale();

    final enBook = await workbookFor(en);
    final enSummary = sheetRows(enBook, 'Sales Summary');
    expect(enSummary.first[0], 'PHARMACY SALES SUMMARY REPORT');
    expect(summaryValue(enSummary, 'Total Transactions'), 1);
    expect(
      (summaryValue(enSummary, 'Net Sales') as num).toDouble(),
      closeTo(450.0, 0.001),
    );
    final enDetail = sheetRows(enBook, 'Sales Detail');
    expect(enDetail.first, contains('Invoice No.'));
    expect(enDetail.first, contains('Status'));
    expect(enDetail[1], contains('Completed'));

    final arBook = await workbookFor(ar);
    final arSummary = sheetRows(arBook, 'Sales Summary');
    expect(arSummary.first[0], 'تقرير ملخص مبيعات الصيدلية');
    expect(summaryValue(arSummary, 'عدد الفواتير'), 1);
    expect(
      (summaryValue(arSummary, 'صافي المبيعات') as num).toDouble(),
      closeTo(450.0, 0.001),
    );
    final arDetail = sheetRows(arBook, 'Sales Detail');
    expect(arDetail.first, contains('رقم الفاتورة'));
    expect(arDetail.first, contains('الحالة'));
    expect(arDetail[1], contains('مكتمل'));
    // No English chrome leaks into the Arabic workbook.
    expect(arDetail.first, isNot(contains('Invoice No.')));
    expect(arDetail[1], isNot(contains('Completed')));
  });

  /// Inflates every FlateDecode stream in the PDF and reassembles the
  /// drawn text. The pdf package emits each word as its own
  /// `[(word)]TJ` run, so runs are joined with single spaces —
  /// multi-word labels then read naturally again.
  String extractPdfText(Uint8List bytes) {
    final operators = StringBuffer();
    final streamMarker = latin1.encode('stream');
    final endMarker = latin1.encode('endstream');

    int indexOf(List<int> needle, int from) {
      outer:
      for (var i = from; i + needle.length <= bytes.length; i++) {
        for (var j = 0; j < needle.length; j++) {
          if (bytes[i + j] != needle[j]) continue outer;
        }
        return i;
      }
      return -1;
    }

    var from = 0;
    while (true) {
      final start = indexOf(streamMarker, from);
      if (start < 0) break;
      var dataStart = start + streamMarker.length;
      if (dataStart < bytes.length && bytes[dataStart] == 13) dataStart++;
      if (dataStart < bytes.length && bytes[dataStart] == 10) dataStart++;
      final end = indexOf(endMarker, dataStart);
      if (end < 0) break;
      try {
        final decoded = ZLibDecoder().convert(bytes.sublist(dataStart, end));
        operators.write(latin1.decode(decoded, allowInvalid: true));
      } catch (_) {
        // Not a flate stream (e.g. the marker matched inside data).
      }
      from = end + endMarker.length;
    }
    final runs = RegExp(
      r'\[\((.*?)\)\]',
      dotAll: true,
    ).allMatches(operators.toString()).map((m) => m.group(1)!);
    return runs.join(' ');
  }

  test('receipt PDF localizes its labels (EN) and generates (AR)', () async {
    final sale = await completedSale();

    final enPdf = await exportService.generateReceiptPdf(
      sale,
      'Export Locale Pharmacy',
      requestedById: adminUserId,
      loc: en,
    );
    expect(enPdf.length, greaterThan(500));
    final enText = extractPdfText(enPdf);
    expect(enText, contains('Subtotal'));
    expect(enText, contains('Discount'));
    expect(enText, contains('Cashier:'));
    expect(enText, contains('Thank you for your visit'));
    // The old Indonesian literals are gone.
    expect(enText, isNot(contains('Diskon')));
    expect(enText, isNot(contains('Pajak')));
    expect(enText, isNot(contains('Kasir')));

    final arPdf = await exportService.generateReceiptPdf(
      sale,
      'Export Locale Pharmacy',
      requestedById: adminUserId,
      loc: ar,
    );
    expect(arPdf.length, greaterThan(500));
  });
}
