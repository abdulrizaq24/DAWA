import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/export_service.dart';

/// Receipt PDF coverage for Phase E7 (finding B-6): generation in
/// both locales, Arabic font embedding, and the render artifacts
/// under `~/workspace/al-fath/review/` that are converted to PNG and
/// visually verified (pdftoppm) as part of the milestone — Arabic
/// glyph visibility/connection/order is a RENDER property and is
/// asserted from the rendered images, not inferred from bytes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late ExportService exportService;

  final pharmacyId = UuidGenerator.v4();
  final adminUserId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final authDao = AuthDao(db);
    exportService = ExportService(AuthorizationService(authDao));

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Receipt Pharmacy'),
        timezone: const drift.Value('Africa/Khartoum'),
      ),
    );
    final pharmacy = await (db.select(
      db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingle();
    PharmacyRuntimeConfig.apply(pharmacy);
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
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  /// A two-item sale with discount and tax so every receipt row
  /// renders. Money values are storage integers, as persisted.
  SaleWithDetails buildSale({required bool arabic}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    Medicine med(String id, String name) => Medicine(
      id: id,
      pharmacyId: pharmacyId,
      categoryId: 'cat-1',
      name: name,
      dosageForm: 'Tablet',
      baseUnit: 'Strip',
      prescriptionStatus: ControlledStatus.otc,
      sellingPrice: ScaledValueConverter.moneyToStorage(100),
      // Schema V4 data-class field (Automatic Selling Price).
      sellingPriceIsOverride: false,
      reorderLevel: 0,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    );
    SaleItem item(String id, String medId, int qty, int unit, int total) =>
        SaleItem(
          id: id,
          saleId: 'sale-1',
          medicineId: medId,
          quantity: qty,
          unitPrice: unit,
          discount: 0,
          total: total,
          createdAt: now,
        );
    return SaleWithDetails(
      sale: Sale(
        id: 'sale-1',
        pharmacyId: pharmacyId,
        soldById: adminUserId,
        invoiceNumber: 'INV-2026-0117',
        subtotal: ScaledValueConverter.moneyToStorage(450.50),
        discount: ScaledValueConverter.moneyToStorage(10.25),
        tax: ScaledValueConverter.moneyToStorage(5.00),
        total: ScaledValueConverter.moneyToStorage(445.25),
        status: SaleStatus.completed,
        saleDate: now,
        createdAt: now,
        updatedAt: now,
      ),
      soldBy: User(
        id: adminUserId,
        pharmacyId: pharmacyId,
        roleId: 'role-admin',
        name: arabic ? 'أحمد خالد' : 'Ahmed Khaled',
        username: 'admin',
        passwordHash: 'hash',
        isActive: true,
        createdAt: now,
        updatedAt: now,
      ),
      items: [
        SaleItemWithMedicineAndBatches(
          item: item(
            'item-1',
            'med-1',
            ScaledValueConverter.quantityToStorage(2),
            ScaledValueConverter.moneyToStorage(100),
            ScaledValueConverter.moneyToStorage(200),
          ),
          medicine: med('med-1', 'Paracetamol 500mg'),
          allocatedBatches: const [],
        ),
        SaleItemWithMedicineAndBatches(
          item: item(
            'item-2',
            'med-2',
            ScaledValueConverter.quantityToStorage(1),
            ScaledValueConverter.moneyToStorage(250.50),
            ScaledValueConverter.moneyToStorage(250.50),
          ),
          medicine: med('med-2', arabic ? 'لاكتوز 500' : 'Lactose 500'),
          allocatedBatches: const [],
        ),
      ],
      payments: const [],
    );
  }

  /// Raw file text + every FlateDecode stream inflated, concatenated:
  /// where font names (/BaseFont) and ToUnicode maps live.
  String pdfText(Uint8List bytes) {
    final out = StringBuffer(String.fromCharCodes(bytes));
    var i = 0;
    while (true) {
      final start = _indexOf(bytes, 'stream', i);
      if (start < 0) break;
      var dataStart = start + 6;
      if (dataStart < bytes.length && bytes[dataStart] == 13) dataStart++;
      if (dataStart < bytes.length && bytes[dataStart] == 10) dataStart++;
      final end = _indexOf(bytes, 'endstream', dataStart);
      if (end < 0) break;
      try {
        final decoded = ZLibCodec().decode(bytes.sublist(dataStart, end));
        out.write(String.fromCharCodes(decoded));
      } catch (_) {
        // Not a flate stream (e.g. an embedded font file is flate too,
        // but object streams may use other filters) — skip.
      }
      i = end + 9;
    }
    return out.toString();
  }

  test('english receipt: valid PDF, no Arabic font embedded', () async {
    final bytes = await exportService.generateReceiptPdf(
      buildSale(arabic: false),
      'Al Shifa Pharmacy',
      requestedById: adminUserId,
      loc: AppLocalizations(const Locale('en')),
    );
    expect(bytes.length, greaterThan(1000));
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    final text = pdfText(bytes);
    expect(text, isNot(contains('Amiri')));
    // E6 evidence retained: the localized English labels are drawn.
    expect(text.replaceAll(RegExp(r'[^A-Za-z]'), ''), contains('Subtotal'));
  });

  test('arabic receipt: Amiri embedded, shaped forms in ToUnicode', () async {
    final bytes = await exportService.generateReceiptPdf(
      buildSale(arabic: true),
      'صيدلية الشفاء',
      requestedById: adminUserId,
      loc: AppLocalizations(const Locale('ar')),
    );
    expect(bytes.length, greaterThan(5000)); // font subset embedded
    final text = pdfText(bytes);
    // The embedded font's PostScript name.
    expect(text, contains('Amiri-Regular'));
    expect(text, contains('FontFile2'));
    // The ToUnicode CMap maps drawn glyphs back to the SHAPED
    // presentation-form codepoints the reshaper emitted (an
    // unshaped pipeline would map to base letters U+0627.. instead
    // and draw with a Latin font entirely).
    expect(
      text.contains('<FE8D>') || text.contains('<FEF5>'),
      isTrue,
      reason: 'expected shaped presentation forms in the ToUnicode map',
    );
  });

  test('render artifacts: EN + AR receipt PDFs written for pdftoppm',
      () async {
    const outDir = '/home/hatch/workspace/al-fath/review';
    final en = await exportService.generateReceiptPdf(
      buildSale(arabic: false),
      'Al Shifa Pharmacy',
      requestedById: adminUserId,
      loc: AppLocalizations(const Locale('en')),
    );
    final ar = await exportService.generateReceiptPdf(
      buildSale(arabic: true),
      'صيدلية الشفاء',
      requestedById: adminUserId,
      loc: AppLocalizations(const Locale('ar')),
    );
    await File('$outDir/e7-english-receipt.pdf').writeAsBytes(en);
    await File('$outDir/e7-arabic-receipt.pdf').writeAsBytes(ar);
    expect(await File('$outDir/e7-arabic-receipt.pdf').exists(), isTrue);
    expect(await File('$outDir/e7-english-receipt.pdf').exists(), isTrue);
  });
}

int _indexOf(Uint8List bytes, String needle, int start) {
  final n = needle.codeUnits;
  outer:
  for (var i = start; i + n.length <= bytes.length; i++) {
    for (var j = 0; j < n.length; j++) {
      if (bytes[i + j] != n[j]) continue outer;
    }
    return i;
  }
  return -1;
}
