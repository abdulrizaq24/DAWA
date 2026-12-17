import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/batch_dao.dart';
import 'package:pharmacy_flutter/data/daos/inventory_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/export_service.dart';
import 'package:pharmacy_flutter/services/sale_service.dart';

import '../support/sales_pin_test_helper.dart';

/// C-7 (Feature 3): the receipt's new payment block. Sales are built
/// through the real [SaleService] (PIN-authorized, C-6) with the
/// transfer reference passed via [SalePaymentInput], persisted to
/// the payment row, and rendered by the real [ExportService]:
/// the method line always prints for a paid sale; the transfer
/// reference line prints ONLY when a reference was recorded.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late SaleService saleService;
  late ExportService exportService;

  final pharmacyId = UuidGenerator.v4();
  final adminId = UuidGenerator.v4();
  final pharmacistId = UuidGenerator.v4();
  final categoryId = UuidGenerator.v4();
  final medicineId = UuidGenerator.v4();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final authDao = AuthDao(db);
    saleService = SaleService(db, SaleDao(db), BatchDao(db), InventoryDao(db));
    exportService = ExportService(AuthorizationService(authDao));

    await authDao.insertPharmacy(
      PharmaciesCompanion(
        id: drift.Value(pharmacyId),
        name: const drift.Value('Transfer Pharmacy'),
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
    final pharmacistRole = await authDao.insertRole(
      RolesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        name: const drift.Value(RoleName.pharmacist),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(adminId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(adminRole.id),
        name: const drift.Value('Admin'),
        username: const drift.Value('admin'),
        passwordHash: const drift.Value('hash'),
      ),
    );
    await authDao.insertUser(
      UsersCompanion(
        id: drift.Value(pharmacistId),
        pharmacyId: drift.Value(pharmacyId),
        roleId: drift.Value(pharmacistRole.id),
        name: const drift.Value('Pharmacist'),
        username: const drift.Value('pharmacist'),
        passwordHash: const drift.Value('hash'),
      ),
    );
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
            sellingPrice: drift.Value(ScaledValueConverter.moneyToStorage(100)),
          ),
        );
    await BatchDao(db).insert(
      BatchesCompanion(
        id: drift.Value(UuidGenerator.v4()),
        pharmacyId: drift.Value(pharmacyId),
        medicineId: drift.Value(medicineId),
        batchNumber: const drift.Value('TRX-001'),
        expiryDate: drift.Value(
          PharmacyTime.expiryDatePlusDays(
            PharmacyTime.todayExpiryString(),
            365,
          ),
        ),
        purchasePrice: drift.Value(ScaledValueConverter.moneyToStorage(70)),
        receivedQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(10),
        ),
        currentQuantity: drift.Value(
          ScaledValueConverter.quantityToStorage(10),
        ),
      ),
    );
    await SalesPinTestHelper.setPin(db, pharmacistId);
  });

  tearDown(() async {
    PharmacyRuntimeConfig.reset();
    await db.close();
  });

  Future<SaleWithDetails> sell({
    required PaymentMethod method,
    String? reference,
  }) async {
    final result = await saleService.createSale(
      pharmacyId: pharmacyId,
      salesPin: SalesPinTestHelper.defaultPin,
      items: [
        SaleCartItemInput(
          medicineId: medicineId,
          medicineName: 'Paracetamol 500mg',
          quantity: 1,
          unitPrice: 100,
        ),
      ],
      payment: SalePaymentInput(
        method: method,
        amount: 100,
        transactionReference: reference,
      ),
    );
    final details = await SaleDao(db).getById(result.sale.id);
    expect(details, isNotNull);
    return details!;
  }

  Future<String> receiptText(SaleWithDetails sale) async {
    final bytes = await exportService.generateReceiptPdf(
      sale,
      'Al Shifa Pharmacy',
      requestedById: adminId,
      loc: AppLocalizations(const Locale('en')),
    );
    return _letters(_pdfText(bytes));
  }

  // The pdf package draws each WORD as its own text chunk with
  // letter-bearing operators (TJ/ET/BT/Td) between chunks, so
  // assertions are per drawn word. In this fixture 'Method' occurs
  // only in the payment-method line and 'Reference' only in the
  // transfer-reference line, which makes them exact discriminators.
  test('bank transfer WITH a reference: method line and reference '
      'line both print', () async {
    final sale = await sell(
      method: PaymentMethod.bankTransfer,
      reference: 'BANKREFXYZ',
    );
    // The chain under test: input → persisted payment row.
    expect(sale.payments, hasLength(1));
    expect(sale.payments.single.transactionReference, 'BANKREFXYZ');

    final text = await receiptText(sale);
    expect(text, contains('Payment'));
    expect(text, contains('Method'));
    expect(text, contains('Bank'));
    expect(text, contains('Reference'));
    expect(text, contains('BANKREFXYZ'));
  });

  test('bank transfer WITHOUT a reference: method line prints, '
      'no reference line', () async {
    final sale = await sell(method: PaymentMethod.bankTransfer);
    expect(sale.payments.single.transactionReference, isNull);

    final text = await receiptText(sale);
    expect(text, contains('Method'));
    expect(text, contains('Bank'));
    expect(text, isNot(contains('Reference')));
  });

  test('cash sale: no transfer reference line', () async {
    final sale = await sell(method: PaymentMethod.cash);

    final text = await receiptText(sale);
    expect(text, contains('Method'));
    expect(text, isNot(contains('Reference')));
  });
}

/// Raw file text + every FlateDecode stream inflated, concatenated
/// (mirrors receipt_pdf_test.dart's extraction).
String _pdfText(Uint8List bytes) {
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
      // Not a flate stream — skip.
    }
    i = end + 9;
  }
  return out.toString();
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

/// Assertions run on the letters-only stream (the normalization
/// receipt_pdf_test.dart uses), which removes the positioning
/// digits between drawn words. The fixture reference is
/// letters-only for the same reason; the persisted-row assertion
/// in the test pins its exact stored value.
String _letters(String text) => text.replaceAll(RegExp(r'[^A-Za-z]'), '');
