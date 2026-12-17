import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/utils/formatters.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/core/utils/scaled_values.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/daos/report_dao.dart';
import 'package:pharmacy_flutter/data/daos/sale_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';

/// Completion Phase B: pharmacy-local business dates.
///
/// Day ranges are built from TZDateTime calendar components in the
/// pharmacy's configured zone, so DST transition days naturally span
/// 23h/25h. The runtime configuration is process-static, so every
/// test sets it explicitly and tearDown resets it.
void main() {
  Future<void> applyConfig({String currency = 'SDG', String? timezone}) async {
    final db = AppDatabase(NativeDatabase.memory());
    final dao = AuthDao(db);
    await dao.insertPharmacy(
      PharmaciesCompanion(
        id: const drift.Value('ph-time'),
        name: const drift.Value('Time Pharmacy'),
        currency: drift.Value(currency),
        timezone: drift.Value(timezone),
      ),
    );
    final row = await dao.getPharmacy();
    await db.close();
    PharmacyRuntimeConfig.apply(row!);
  }

  tearDown(() {
    PharmacyRuntimeConfig.reset();
  });

  group('PharmacyTime.dayRangeMs', () {
    test('Africa/Khartoum (UTC+2, no DST): a plain 24h day', () async {
      await applyConfig(timezone: 'Africa/Khartoum');
      // 10:00 UTC == 12:00 in Khartoum on 2026-06-15.
      final range = PharmacyTime.dayRangeMs(DateTime.utc(2026, 6, 15, 10));
      expect(range.startMs, DateTime.utc(2026, 6, 14, 22).millisecondsSinceEpoch);
      expect(range.endMs, DateTime.utc(2026, 6, 15, 22).millisecondsSinceEpoch);
      expect(range.endMs - range.startMs, const Duration(hours: 24).inMilliseconds);
    });

    test('null timezone falls back to Africa/Khartoum', () async {
      await applyConfig(timezone: null);
      expect(PharmacyTime.location.name, 'Africa/Khartoum');
      final range = PharmacyTime.dayRangeMs(DateTime.utc(2026, 6, 15, 10));
      expect(range.startMs, DateTime.utc(2026, 6, 14, 22).millisecondsSinceEpoch);
    });

    test(
      'America/New_York spring-forward 2026-03-08 spans 23 hours',
      () async {
        await applyConfig(timezone: 'America/New_York');
        final range = PharmacyTime.dayRangeMs(DateTime.utc(2026, 3, 8, 12));
        // Local midnight Mar 8 is EST (UTC-5) = 05:00 UTC; local
        // midnight Mar 9 is EDT (UTC-4) = 04:00 UTC.
        expect(
          range.startMs,
          DateTime.utc(2026, 3, 8, 5).millisecondsSinceEpoch,
        );
        expect(
          range.endMs,
          DateTime.utc(2026, 3, 9, 4).millisecondsSinceEpoch,
        );
        expect(
          range.endMs - range.startMs,
          const Duration(hours: 23).inMilliseconds,
        );
      },
    );

    test('America/New_York fall-back 2026-11-01 spans 25 hours', () async {
      await applyConfig(timezone: 'America/New_York');
      final range = PharmacyTime.dayRangeMs(DateTime.utc(2026, 11, 1, 12));
      // Local midnight Nov 1 is EDT (UTC-4) = 04:00 UTC; local
      // midnight Nov 2 is EST (UTC-5) = 05:00 UTC.
      expect(
        range.startMs,
        DateTime.utc(2026, 11, 1, 4).millisecondsSinceEpoch,
      );
      expect(
        range.endMs,
        DateTime.utc(2026, 11, 2, 5).millisecondsSinceEpoch,
      );
      expect(
        range.endMs - range.startMs,
        const Duration(hours: 25).inMilliseconds,
      );
    });

    test(
      'instants just before/after pharmacy-local midnight land in '
      'the correct day (Asia/Tokyo, ahead of UTC)',
      () async {
        await applyConfig(timezone: 'Asia/Tokyo');
        // Tokyo is UTC+9: local midnight of 2026-01-02 is
        // 2026-01-01T15:00:00Z.
        final before = PharmacyTime.dayRangeMs(
          DateTime.utc(2026, 1, 1, 14, 59, 59),
        );
        expect(
          before.startMs,
          DateTime.utc(2025, 12, 31, 15).millisecondsSinceEpoch,
        );
        expect(before.endMs, DateTime.utc(2026, 1, 1, 15).millisecondsSinceEpoch);

        final after = PharmacyTime.dayRangeMs(DateTime.utc(2026, 1, 1, 15));
        expect(after.startMs, DateTime.utc(2026, 1, 1, 15).millisecondsSinceEpoch);
        expect(after.endMs, DateTime.utc(2026, 1, 2, 15).millisecondsSinceEpoch);
      },
    );
  });

  group('PharmacyTime.daysRangeMs', () {
    test('spans 7 calendar days ending today in-zone', () async {
      await applyConfig(timezone: 'Africa/Khartoum');
      final range = PharmacyTime.daysRangeMs(7);
      // No DST in Khartoum: exactly 7 x 24h.
      expect(
        range.endMs - range.startMs,
        const Duration(days: 7).inMilliseconds,
      );
      expect(range.endMs, PharmacyTime.todayRangeMs().endMs);

      final todayLocal = PharmacyTime.toLocal(DateTime.now());
      final startLocal = PharmacyTime.toLocal(
        DateTime.fromMillisecondsSinceEpoch(range.startMs),
      );
      expect(startLocal.hour, 0);
      expect(startLocal.minute, 0);
      final expectedStart = DateTime(
        todayLocal.year,
        todayLocal.month,
        todayLocal.day - 6,
      );
      expect(startLocal.year, expectedStart.year);
      expect(startLocal.month, expectedStart.month);
      expect(startLocal.day, expectedStart.day);
    });

    test('daysRangeMs(1) equals todayRangeMs', () async {
      await applyConfig(timezone: 'Africa/Khartoum');
      final one = PharmacyTime.daysRangeMs(1);
      final today = PharmacyTime.todayRangeMs();
      expect(one.startMs, today.startMs);
      expect(one.endMs, today.endMs);
    });
  });

  group('AppFormatters with the runtime configuration', () {
    test('USD: dollar symbol and 2 decimals', () async {
      await applyConfig(currency: 'USD', timezone: 'Africa/Khartoum');
      final formatted = AppFormatters.currency(1234.5);
      expect(formatted, contains('\$'));
      expect(formatted, contains('1,234.50'));
    });

    test('SDG: code label and the ISO-standard 2 decimals', () async {
      await applyConfig(currency: 'SDG', timezone: 'Africa/Khartoum');
      final formatted = AppFormatters.currency(1234.5);
      expect(formatted, contains('SDG'));
      expect(formatted, contains('1,234.50'));
    });

    test('dateTime converts the instant into the pharmacy zone', () async {
      await applyConfig(timezone: 'Asia/Tokyo');
      // 15:30 UTC == 00:30 the NEXT day in Tokyo (UTC+9).
      expect(
        AppFormatters.dateTime(DateTime.utc(2026, 1, 1, 15, 30)),
        '02/01/2026 00:30',
      );
      expect(AppFormatters.date(DateTime.utc(2026, 1, 1, 15, 30)), '02/01/2026');
    });

    test('dateCalendar never timezone-shifts a calendar date', () async {
      await applyConfig(timezone: 'Asia/Tokyo');
      expect(AppFormatters.dateCalendar(DateTime(2027, 3, 5)), '05/03/2027');
      expect(AppFormatters.dateSql(DateTime(2027, 3, 5)), '2027-03-05');
    });
  });

  group('ReportDao with a PharmacyTime range (integration)', () {
    test(
      'a completed sale at the pharmacy-local day boundary is '
      'included; one just outside is excluded',
      () async {
        await applyConfig(timezone: 'Asia/Tokyo');
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final authDao = AuthDao(db);
        await authDao.insertPharmacy(
          PharmaciesCompanion(
            id: const drift.Value('ph-report'),
            name: const drift.Value('Report Pharmacy'),
            timezone: const drift.Value('Asia/Tokyo'),
          ),
        );
        final saleDao = SaleDao(db);
        // Tokyo day 2026-01-02 == [2026-01-01T15:00Z, 2026-01-02T15:00Z).
        final range = PharmacyTime.dayRangeMs(DateTime.utc(2026, 1, 1, 20));
        expect(range.startMs, DateTime.utc(2026, 1, 1, 15).millisecondsSinceEpoch);

        Future<void> seedSale(String id, int saleDateMs, int total) {
          return saleDao.insertSale(
            SalesCompanion(
              id: drift.Value(id),
              pharmacyId: const drift.Value('ph-report'),
              invoiceNumber: drift.Value('INV-$id'),
              subtotal: drift.Value(total),
              total: drift.Value(total),
              status: const drift.Value(SaleStatus.completed),
              saleDate: drift.Value(saleDateMs),
              createdAt: drift.Value(saleDateMs),
              updatedAt: drift.Value(saleDateMs),
            ),
          );
        }

        // Exactly at pharmacy-local midnight (inside), and 1 ms
        // before it (outside, previous Tokyo day).
        await seedSale('sale-inside', range.startMs, 10000);
        await seedSale('sale-outside', range.startMs - 1, 99000);

        final summary = await ReportDao(db).getFinancialSummary(
          'ph-report',
          startDate: DateTime.fromMillisecondsSinceEpoch(range.startMs),
          endDate: DateTime.fromMillisecondsSinceEpoch(range.endMs - 1),
        );
        expect(summary.totalTransactions, 1);
        expect(
          summary.grossSales,
          ScaledValueConverter.storageToMoney(10000),
        );
      },
    );
  });
}
