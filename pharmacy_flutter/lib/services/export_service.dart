import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../core/localization/app_localizations.dart';
import '../core/utils/formatters.dart';
import '../core/utils/pharmacy_time.dart';
import '../core/utils/scaled_values.dart';
import '../core/utils/storage_values.dart';
import '../data/daos/report_dao.dart';
import '../data/daos/sale_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';
import 'arabic_reshaper.dart';
import 'authorization_service.dart';

abstract class IExportService {
  Future<Uint8List> generateReceiptPdf(
    SaleWithDetails sale,
    String pharmacyName, {
    required String requestedById,
    required AppLocalizations loc,
  });
  Future<List<int>> generateSalesReportExcel({
    required SalesFinancialSummary summary,
    required List<TopSellingMedicine> topSelling,
    required List<SaleWithDetails> sales,
    required String requestedById,
    required AppLocalizations loc,
    // Phase E7 optional sections: when a caller supplies them, the
    // workbook gains the payment-method block (B-4) and the stock /
    // expiry report sheets (B-5/C-8). When absent, the workbook is
    // structurally identical to the pre-E7 output.
    List<PaymentMethodSummary>? paymentSummaries,
    List<StockReportRow>? stockRows,
    List<ExpiryReportRow>? expiryRows,
    double? expiredStockValue,
  });
}

class ExportService implements IExportService {
  final AuthorizationService _authz;

  const ExportService(this._authz);

  /// The bundled Arabic font (Amiri, SIL OFL 1.1 — see
  /// assets/fonts/OFL.txt), loaded once and cached. The pdf
  /// package's built-in Helvetica covers Latin/WinAnsi only, so an
  /// Arabic receipt rendered with it silently drops every Arabic
  /// glyph (Phase E6 limitation, closed by Phase E7).
  static Future<pw.Font>? _arabicFontFuture;

  static Future<pw.Font> _loadArabicFont() {
    return _arabicFontFuture ??= () async {
      final data = await rootBundle.load('assets/fonts/Amiri-Regular.ttf');
      return pw.Font.ttf(data);
    }();
  }

  @override
  Future<Uint8List> generateReceiptPdf(
    SaleWithDetails sale,
    String pharmacyName, {
    required String requestedById,
    required AppLocalizations loc,
  }) async {
    await _authz.requirePermission(requestedById, Permission.viewExportReports);
    final pdf = pw.Document();

    // Arabic receipts (Phase E7, finding B-6): the bundled Amiri
    // font supplies the glyphs and every Arabic-capable string is
    // shaped + visually ordered by [shapeArabicText] — under its
    // default build flags the pdf package cannot do this itself
    // (see the note at the page build below). Latin receipts keep
    // the exact pre-E7 rendering (Helvetica, no shaping).
    final arabic = loc.locale.languageCode == 'ar';
    final arabicFont = arabic ? await _loadArabicFont() : null;
    String s(String text) => arabic ? shapeArabicText(text) : text;

    // C-7 (Feature 3): the payment the receipt reports — the
    // COMPLETED one when the sale has one (the reports-page
    // convention: the money that actually settled), otherwise the
    // first payment row; null when the sale carries no payments, in
    // which case the receipt prints no payment block at all. The
    // customer's transfer reference prints only when one was
    // actually recorded (non-blank).
    final Payment? receiptPayment = () {
      for (final p in sale.payments) {
        if (p.status == PaymentStatus.completed) return p;
      }
      return sale.payments.isEmpty ? null : sale.payments.first;
    }();
    final receiptReference = receiptPayment?.transactionReference;
    final hasReceiptReference =
        receiptReference != null && receiptReference.trim().isNotEmpty;

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.roll80,
        margin: const pw.EdgeInsets.all(10),
        // Every style slot gets the Arabic font: the package falls
        // back to built-in Helvetica for any slot left unset, and
        // Helvetica has no Arabic glyphs (an italic line would
        // render as empty boxes).
        theme: arabicFont == null
            ? null
            : pw.ThemeData.withFont(
                base: arabicFont,
                bold: arabicFont,
                italic: arabicFont,
                boldItalic: arabicFont,
              ),
        build: (pw.Context context) {
          final content = pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Center(
                child: pw.Text(
                  s(pharmacyName),
                  style: pw.TextStyle(
                    fontSize: 14,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              ),
              pw.SizedBox(height: 4),
              pw.Center(
                child: pw.Text(
                  s('${loc.t('invoiceNo')} ${sale.sale.invoiceNumber}'),
                  style: const pw.TextStyle(fontSize: 9),
                ),
              ),
              pw.Center(
                child: pw.Text(
                  // Pharmacy-timezone rendering (Phase B), shared
                  // with every other sale-date display.
                  AppFormatters.dateTime(msToDateTime(sale.sale.saleDate)),
                  style: const pw.TextStyle(fontSize: 9),
                ),
              ),
              pw.Divider(thickness: 0.5),
              ...sale.items.map((item) {
                return pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(vertical: 2),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        s(item.medicine.name),
                        style: pw.TextStyle(
                          fontSize: 9,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text(
                            '${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(item.item.quantity))} x ${AppFormatters.currency(ScaledValueConverter.storageToMoney(item.item.unitPrice))}',
                            style: const pw.TextStyle(fontSize: 8),
                          ),
                          pw.Text(
                            AppFormatters.currency(
                              ScaledValueConverter.storageToMoney(
                                item.item.total,
                              ),
                            ),
                            style: const pw.TextStyle(fontSize: 8),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              }),
              pw.Divider(thickness: 0.5),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    s(loc.t('subtotal')),
                    style: const pw.TextStyle(fontSize: 9),
                  ),
                  pw.Text(
                    AppFormatters.currency(
                      ScaledValueConverter.storageToMoney(sale.sale.subtotal),
                    ),
                    style: const pw.TextStyle(fontSize: 9),
                  ),
                ],
              ),
              if (sale.sale.discount > 0)
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                    s(loc.t('discount')),
                    style: const pw.TextStyle(fontSize: 9),
                  ),
                    pw.Text(
                      '-${AppFormatters.currency(ScaledValueConverter.storageToMoney(sale.sale.discount))}',
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                  ],
                ),
              if (sale.sale.tax > 0)
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                    s(loc.t('tax')),
                    style: const pw.TextStyle(fontSize: 9),
                  ),
                    pw.Text(
                      AppFormatters.currency(
                        ScaledValueConverter.storageToMoney(sale.sale.tax),
                      ),
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                  ],
                ),
              pw.Divider(thickness: 0.5),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    s(loc.t('total')),
                    style: pw.TextStyle(
                      fontSize: 10,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.Text(
                    AppFormatters.currency(
                      ScaledValueConverter.storageToMoney(sale.sale.total),
                    ),
                    style: pw.TextStyle(
                      fontSize: 10,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ],
              ),
              if (receiptPayment != null) ...[
                pw.SizedBox(height: 4),
                pw.Text(
                  s(
                    '${loc.t('paymentMethod')}: '
                    '${loc.t(receiptPayment.paymentMethod.localizationKey)}',
                  ),
                  style: const pw.TextStyle(fontSize: 9),
                ),
                if (hasReceiptReference)
                  pw.Text(
                    s('${loc.t('transferReference')}: $receiptReference'),
                    style: const pw.TextStyle(fontSize: 9),
                  ),
              ],
              pw.SizedBox(height: 10),
              pw.Center(
                child: pw.Text(
                  s('${loc.t('cashier')}: ${sale.soldBy?.name ?? '-'}'),
                  style: const pw.TextStyle(fontSize: 8),
                ),
              ),
              pw.Center(
                child: pw.Text(
                  s(loc.t('receiptThankYou')),
                  style: pw.TextStyle(
                    fontSize: 8,
                    fontStyle: pw.FontStyle.italic,
                  ),
                ),
              ),
            ],
          );
          // The strings are drawn in an LTR text context ON
          // PURPOSE, including for Arabic: they are already in
          // visual order via [s], and the pdf package applies its
          // own bidi reordering to RTL-directed text, which would
          // reverse the pre-shaped runs a second time. Its built-in
          // Arabic shaping (use_arabic) is off unless a build-time
          // dart-define enables it, and its default bidi path maps
          // Arabic letters to isolated glyphs only — no contextual
          // joining. The in-tree reshaper in arabic_reshaper.dart
          // is what makes joined Arabic possible here;
          // render-verified in Phase E7.
          return content;
        },
      ),
    );

    return pdf.save();
  }

  @override
  Future<List<int>> generateSalesReportExcel({
    required SalesFinancialSummary summary,
    required List<TopSellingMedicine> topSelling,
    required List<SaleWithDetails> sales,
    required String requestedById,
    required AppLocalizations loc,
    List<PaymentMethodSummary>? paymentSummaries,
    List<StockReportRow>? stockRows,
    List<ExpiryReportRow>? expiryRows,
    double? expiredStockValue,
  }) async {
    await _authz.requirePermission(requestedById, Permission.viewExportReports);
    final excel = Excel.createExcel();
    // Sheet names stay stable identifiers (they are workbook
    // structure, referenced by readers); all visible titles, labels,
    // headers, and status values inside the sheets are localized
    // through [loc] (Phase E6, findings B-7/E-6).
    final Sheet sheet = excel['Sales Summary'];

    sheet.appendRow([TextCellValue(loc.t('exportReportTitle'))]);
    sheet.appendRow([TextCellValue('')]);
    sheet.appendRow([
      TextCellValue(loc.t('exportMetric')),
      TextCellValue(loc.t('exportValue')),
    ]);
    sheet.appendRow([
      TextCellValue(loc.t('totalTransactions')),
      IntCellValue(summary.totalTransactions),
    ]);
    sheet.appendRow([
      TextCellValue(loc.t('grossSales')),
      DoubleCellValue(summary.grossSales),
    ]);
    sheet.appendRow([
      TextCellValue(loc.t('totalDiscount')),
      DoubleCellValue(summary.totalDiscount),
    ]);
    sheet.appendRow([
      TextCellValue(loc.t('netSales')),
      DoubleCellValue(summary.netSales),
    ]);
    sheet.appendRow([
      TextCellValue(loc.t('cogs')),
      DoubleCellValue(summary.totalCogs),
    ]);
    sheet.appendRow([
      TextCellValue(loc.t('grossProfit')),
      DoubleCellValue(summary.grossProfit),
    ]);
    sheet.appendRow([
      TextCellValue(loc.t('marginPercent')),
      DoubleCellValue(summary.grossMarginPercentage),
    ]);

    sheet.appendRow([TextCellValue('')]);
    sheet.appendRow([TextCellValue(loc.t('topSellingMedicines'))]);
    sheet.appendRow([
      TextCellValue(loc.t('medicineName')),
      TextCellValue(loc.t('unitsSold')),
      TextCellValue(loc.t('totalRevenue')),
    ]);
    for (final item in topSelling) {
      sheet.appendRow([
        TextCellValue(item.medicineName),
        DoubleCellValue(item.totalQuantity),
        DoubleCellValue(item.totalRevenue),
      ]);
    }

    // Payment-method block (Phase E7, finding B-4): the same
    // completed population as the summary above, broken down by how
    // customers paid. Optional: only rendered when the caller
    // fetched the summaries.
    if (paymentSummaries != null) {
      sheet.appendRow([TextCellValue('')]);
      sheet.appendRow([TextCellValue(loc.t('paymentMethods'))]);
      sheet.appendRow([
        TextCellValue(loc.t('paymentMethod')),
        TextCellValue(loc.t('transactions')),
        TextCellValue(loc.t('total')),
      ]);
      for (final p in paymentSummaries) {
        sheet.appendRow([
          TextCellValue(loc.t(p.method.localizationKey)),
          IntCellValue(p.transactionCount),
          DoubleCellValue(p.totalAmount),
        ]);
      }
    }

    // Detail sheet: the `sales` parameter was previously accepted and then
    // silently ignored, so the exported report contained no transactions
    // at all (review 02, M12).
    final Sheet detail = excel['Sales Detail'];
    detail.appendRow([
      TextCellValue(loc.t('invoiceNo')),
      TextCellValue(loc.t('date')),
      TextCellValue(loc.t('cashier')),
      TextCellValue(loc.t('items')),
      TextCellValue(loc.t('subtotal')),
      TextCellValue(loc.t('discount')),
      TextCellValue(loc.t('tax')),
      TextCellValue(loc.t('total')),
      TextCellValue(loc.t('status')),
    ]);
    for (final s in sales) {
      detail.appendRow([
        TextCellValue(s.sale.invoiceNumber),
        TextCellValue(msToDateTime(s.sale.saleDate).toIso8601String()),
        TextCellValue(s.soldBy?.name ?? '-'),
        IntCellValue(s.items.length),
        DoubleCellValue(ScaledValueConverter.storageToMoney(s.sale.subtotal)),
        DoubleCellValue(ScaledValueConverter.storageToMoney(s.sale.discount)),
        DoubleCellValue(ScaledValueConverter.storageToMoney(s.sale.tax)),
        DoubleCellValue(ScaledValueConverter.storageToMoney(s.sale.total)),
        // Localized status label via the same key the badges use
        // (Phase E2 presentation layer), not the raw enum name.
        TextCellValue(loc.t(s.sale.status.localizationKey)),
      ]);
    }

    // Stock report sheet (Phase E7, findings B-5/C-8): current-state
    // snapshot rows from ReportDao — usable (FEFO-sellable) and
    // physical quantities kept separate, low-stock rows labelled.
    // Like the other sheet names, the tab name stays a stable
    // structural identifier; content is localized through [loc].
    if (stockRows != null) {
      final Sheet stock = excel['Stock Report'];
      stock.appendRow([TextCellValue(loc.t('stockReport'))]);
      stock.appendRow([TextCellValue('')]);
      stock.appendRow([
        TextCellValue(loc.t('medicineName')),
        TextCellValue(loc.t('category')),
        TextCellValue(loc.t('usableStock')),
        TextCellValue(loc.t('physicalStock')),
        TextCellValue(loc.t('reorderLevel')),
        TextCellValue(loc.t('status')),
      ]);
      for (final row in stockRows) {
        stock.appendRow([
          TextCellValue(row.medicineName),
          TextCellValue(row.categoryName),
          DoubleCellValue(row.usableQuantity),
          DoubleCellValue(row.physicalQuantity),
          DoubleCellValue(row.reorderLevel),
          TextCellValue(row.isLowStock ? loc.t('tabLowStock') : ''),
        ]);
      }
    }

    // Expiry report sheet (Phase E7, findings B-5/C-8): batches still
    // holding stock with their pharmacy-calendar classification,
    // headed by the expired-stock valuation (purchase-price based,
    // computed by ReportDao — never selling price).
    if (expiryRows != null) {
      final Sheet expiry = excel['Expiry Report'];
      expiry.appendRow([TextCellValue(loc.t('expiryReport'))]);
      if (expiredStockValue != null) {
        expiry.appendRow([
          TextCellValue(loc.t('expiredStockValue')),
          DoubleCellValue(expiredStockValue),
        ]);
      }
      expiry.appendRow([TextCellValue('')]);
      expiry.appendRow([
        TextCellValue(loc.t('medicineName')),
        TextCellValue(loc.t('batchNumber')),
        TextCellValue(loc.t('expiry')),
        TextCellValue(loc.t('quantity')),
        TextCellValue(loc.t('status')),
      ]);
      for (final row in expiryRows) {
        expiry.appendRow([
          TextCellValue(row.medicineName),
          TextCellValue(row.batchNumber),
          // Canonical calendar-date text (yyyy-MM-dd) — expiry dates
          // are calendar dates, never instants (Phase B/E3).
          TextCellValue(row.expiryDate),
          DoubleCellValue(row.quantity),
          TextCellValue(
            loc.t(switch (row.classification) {
              BatchExpiryClass.expired => 'expiryStatusExpired',
              BatchExpiryClass.expiringSoon => 'expiryStatusSoon',
              BatchExpiryClass.healthy => 'expiryStatusOk',
            }),
          ),
        ]);
      }
    }

    final bytes = excel.encode();
    if (bytes == null) {
      // Never hand the caller an empty file that looks like success.
      throw StateError('Failed to encode the Excel sales report.');
    }
    return bytes;
  }
}
