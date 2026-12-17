import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_runtime_config.dart';
import 'package:pharmacy_flutter/core/utils/pharmacy_time.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';

/// Phase E3 (decision on finding C-6): expiry classification follows
/// the PHARMACY's configured timezone, not the device clock's zone.
///
/// Every assertion below uses FIXED instants passed via `at:`, so the
/// pharmacy-local date is fully determined by the configured zone —
/// the device timezone of the machine running the test can never
/// change the outcome. Stored expiry strings are calendar dates and
/// are never rewritten by any of these helpers.
void main() {
  Future<void> applyConfig({required String timezone}) async {
    final db = AppDatabase(NativeDatabase.memory());
    final dao = AuthDao(db);
    await dao.insertPharmacy(
      PharmaciesCompanion(
        id: const drift.Value('ph-expiry'),
        name: const drift.Value('Expiry Pharmacy'),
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

  group('America/New_York — pharmacy day vs UTC day divergence', () {
    test(
      'late evening in New York: a batch expiring on the pharmacy '
      'date is NOT expired, even though UTC is already the next day',
      () async {
        await applyConfig(timezone: 'America/New_York');
        // 2026-01-02T04:30Z == Jan 1, 23:30 in New York (EST, UTC-5).
        final at = DateTime.utc(2026, 1, 2, 4, 30);
        expect(at.day, 2, reason: 'the UTC calendar date is Jan 2');
        expect(PharmacyTime.todayExpiryString(at: at), '2026-01-01');
        // Device/UTC-calendar logic would call this batch expired;
        // on the pharmacy calendar it is usable for its whole day.
        expect(
          PharmacyTime.classifyExpiry('2026-01-01', at: at),
          BatchExpiryClass.expiringSoon,
        );
        expect(PharmacyTime.daysUntilExpiry('2026-01-01', at: at), 0);
        expect(
          PharmacyTime.classifyExpiry('2025-12-31', at: at),
          BatchExpiryClass.expired,
        );
      },
    );

    test(
      'the same batch becomes expired the moment the pharmacy-local '
      'date advances past its expiry date',
      () async {
        await applyConfig(timezone: 'America/New_York');
        // 2026-01-02T05:30Z == Jan 2, 00:30 in New York.
        final at = DateTime.utc(2026, 1, 2, 5, 30);
        expect(PharmacyTime.todayExpiryString(at: at), '2026-01-02');
        expect(
          PharmacyTime.classifyExpiry('2026-01-01', at: at),
          BatchExpiryClass.expired,
        );
        expect(PharmacyTime.daysUntilExpiry('2026-01-01', at: at), -1);
      },
    );

    test(
      'DST spring-forward day: the local date is Mar 8 and the '
      'next-day difference is exactly 1 calendar day',
      () async {
        await applyConfig(timezone: 'America/New_York');
        // 2026-03-08T08:30Z == 04:30 EDT (clocks sprang forward at
        // 07:00Z that morning). Elapsed-time math between the two
        // local midnights spans only 23 hours; calendar math must
        // still answer 1.
        final at = DateTime.utc(2026, 3, 8, 8, 30);
        expect(PharmacyTime.todayExpiryString(at: at), '2026-03-08');
        expect(PharmacyTime.daysUntilExpiry('2026-03-09', at: at), 1);
        expect(PharmacyTime.daysUntilExpiry('2026-03-08', at: at), 0);
        expect(
          PharmacyTime.classifyExpiry('2026-03-09', at: at),
          BatchExpiryClass.expiringSoon,
        );
      },
    );
  });

  group('Pacific/Kiritimati (UTC+14) — pharmacy ahead of UTC', () {
    test(
      'a batch expiring on the pharmacy date is usable while UTC is '
      'still on the previous day',
      () async {
        await applyConfig(timezone: 'Pacific/Kiritimati');
        // 2026-06-01T11:00Z == Jun 2, 01:00 in Kiritimati.
        final at = DateTime.utc(2026, 6, 1, 11);
        expect(at.day, 1, reason: 'the UTC calendar date is Jun 1');
        expect(PharmacyTime.todayExpiryString(at: at), '2026-06-02');
        expect(PharmacyTime.daysUntilExpiry('2026-06-02', at: at), 0);
        expect(
          PharmacyTime.classifyExpiry('2026-06-02', at: at),
          BatchExpiryClass.expiringSoon,
        );
        // Jun 1 is "today" in UTC but already yesterday — expired —
        // on the pharmacy calendar.
        expect(
          PharmacyTime.classifyExpiry('2026-06-01', at: at),
          BatchExpiryClass.expired,
        );
      },
    );
  });

  group('daysUntilExpiry — pure calendar differences', () {
    test('tomorrow is 1, today is 0, yesterday is -1', () async {
      await applyConfig(timezone: 'Africa/Khartoum');
      // 10:00 UTC == 12:00 in Khartoum on 2026-06-15.
      final at = DateTime.utc(2026, 6, 15, 10);
      expect(PharmacyTime.todayExpiryString(at: at), '2026-06-15');
      expect(PharmacyTime.daysUntilExpiry('2026-06-16', at: at), 1);
      expect(PharmacyTime.daysUntilExpiry('2026-06-15', at: at), 0);
      expect(PharmacyTime.daysUntilExpiry('2026-06-14', at: at), -1);
    });

    test(
      'time of day never leaks into the result: late evening gives '
      'the same answers as early morning of the same pharmacy day',
      () async {
        await applyConfig(timezone: 'Africa/Khartoum');
        final early = DateTime.utc(2026, 6, 14, 22, 30); // 00:30 local
        final late = DateTime.utc(2026, 6, 15, 21, 30); // 23:30 local
        for (final expiry in ['2026-06-14', '2026-06-15', '2026-06-16']) {
          expect(
            PharmacyTime.daysUntilExpiry(expiry, at: late),
            PharmacyTime.daysUntilExpiry(expiry, at: early),
            reason: 'same pharmacy day must classify $expiry identically',
          );
        }
        expect(PharmacyTime.daysUntilExpiry('2026-06-16', at: late), 1);
      },
    );
  });

  group('classifyExpiry — threshold boundaries (shared 60-day window)', () {
    test(
      'today..today+60 is expiringSoon, today+61 is healthy, '
      'yesterday is expired',
      () async {
        await applyConfig(timezone: 'Africa/Khartoum');
        final at = DateTime.utc(2026, 6, 15, 10); // Jun 15 local
        expect(
          PharmacyTime.classifyExpiry('2026-06-15', at: at),
          BatchExpiryClass.expiringSoon,
        );
        expect(
          PharmacyTime.classifyExpiry('2026-08-14', at: at), // +60 days
          BatchExpiryClass.expiringSoon,
        );
        expect(
          PharmacyTime.classifyExpiry('2026-08-15', at: at), // +61 days
          BatchExpiryClass.healthy,
        );
        expect(
          PharmacyTime.classifyExpiry('2026-06-14', at: at),
          BatchExpiryClass.expired,
        );
      },
    );

    test('a custom threshold is honoured', () async {
      await applyConfig(timezone: 'Africa/Khartoum');
      final at = DateTime.utc(2026, 6, 15, 10);
      expect(
        PharmacyTime.classifyExpiry('2026-06-25', at: at, thresholdDays: 10),
        BatchExpiryClass.expiringSoon,
      );
      expect(
        PharmacyTime.classifyExpiry('2026-06-26', at: at, thresholdDays: 10),
        BatchExpiryClass.healthy,
      );
    });

    test('classification is pure and deterministic', () async {
      await applyConfig(timezone: 'America/New_York');
      final at = DateTime.utc(2026, 1, 2, 4, 30);
      const expiry = '2026-01-01';
      final first = PharmacyTime.classifyExpiry(expiry, at: at);
      final second = PharmacyTime.classifyExpiry(expiry, at: at);
      expect(first, second);
      expect(expiry, '2026-01-01', reason: 'the input is never mutated');
    });
  });
}
