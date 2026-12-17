import 'package:timezone/timezone.dart' as tz;

import '../constants/app_constants.dart';
import 'pharmacy_runtime_config.dart';
import 'storage_values.dart';

/// Lifecycle classification of a batch relative to the pharmacy-local
/// calendar (Phase E3, finding C-6): the batch is usable through the
/// whole of its expiry date, becomes [expired] only when the
/// pharmacy-local calendar date advances beyond the expiry date, and
/// is [expiringSoon] while it is usable but within the shared
/// "expiring soon" window ([expiringSoonThresholdDays]).
enum BatchExpiryClass { expired, expiringSoon, healthy }

/// Pharmacy-local business-date arithmetic (Completion Phase B).
///
/// Stored timestamps remain epoch-millisecond UTC instants everywhere;
/// this helper only decides how an instant maps onto the pharmacy's
/// configured calendar. Day boundaries are built from TZDateTime
/// year/month/day components in the configured location, so a
/// daylight-saving transition day is naturally 23 or 25 hours long —
/// the range endpoints are the zone's real midnights, never
/// `instant ± 24h`.
class PharmacyTime {
  PharmacyTime._();

  /// The pharmacy's configured timezone.
  static tz.Location get location => PharmacyRuntimeConfig.location;

  /// The instant [instant] expressed in the pharmacy timezone, for
  /// display formatting.
  static tz.TZDateTime toLocal(DateTime instant) {
    return tz.TZDateTime.from(instant, location);
  }

  /// The pharmacy-local calendar day containing [instant], as a
  /// half-open UTC epoch-ms range `[startMs, endMs)`: local midnight
  /// at the start of that day to local midnight at the start of the
  /// next.
  static ({int startMs, int endMs}) dayRangeMs(DateTime instant) {
    final local = toLocal(instant);
    final start = tz.TZDateTime(location, local.year, local.month, local.day);
    final end = tz.TZDateTime(
      location,
      local.year,
      local.month,
      local.day + 1,
    );
    return (
      startMs: start.millisecondsSinceEpoch,
      endMs: end.millisecondsSinceEpoch,
    );
  }

  /// Today's pharmacy-local calendar day (see [dayRangeMs]).
  static ({int startMs, int endMs}) todayRangeMs() {
    return dayRangeMs(DateTime.now());
  }

  /// A window of [days] whole pharmacy-local calendar days ending
  /// today: from local midnight of the day `days - 1` days ago to
  /// local midnight at the start of tomorrow. Used for the report
  /// presets ("last 7 days" = today plus the six preceding local
  /// calendar days — a deliberate change from the previous rolling
  /// 24-hour windows, so presets align with business days). A [days]
  /// below 1 is treated as 1 (today only).
  static ({int startMs, int endMs}) daysRangeMs(int days) {
    final count = days < 1 ? 1 : days;
    final nowLocal = tz.TZDateTime.now(location);
    final start = tz.TZDateTime(
      location,
      nowLocal.year,
      nowLocal.month,
      nowLocal.day - (count - 1),
    );
    final end = tz.TZDateTime(
      location,
      nowLocal.year,
      nowLocal.month,
      nowLocal.day + 1,
    );
    return (
      startMs: start.millisecondsSinceEpoch,
      endMs: end.millisecondsSinceEpoch,
    );
  }

  // -----------------------------------------------------------------
  // Expiry classification (Phase E3, decision on finding C-6).
  //
  // Batch expiry dates are stored as calendar dates (`yyyy-MM-dd`
  // TEXT) — they are NOT instants and are never converted or shifted
  // as timestamps. What Phase E3 changes is only WHICH calendar
  // supplies "today": expiry classification now follows the pharmacy's
  // configured timezone (this class), not the device clock's zone
  // (the device-local primitive `todayExpiryString()` in
  // storage_values.dart). All helpers below are pure functions of
  // their arguments plus the configured location: they never read or
  // write stored data.
  // -----------------------------------------------------------------

  /// The pharmacy-local calendar date of [at] (default: now) as a
  /// canonical expiry string `yyyy-MM-dd` — the reference "today" for
  /// every expiry comparison (FEFO, expiring/expired partitions,
  /// low-stock usability).
  static String todayExpiryString({DateTime? at}) {
    final local = toLocal(at ?? DateTime.now());
    return dateToExpiryString(DateTime(local.year, local.month, local.day));
  }

  /// A canonical expiry string parsed as a UTC calendar date, for
  /// pure calendar arithmetic (no timezone, no time-of-day).
  static DateTime _utcCalendarDate(String expiryDate) {
    final parsed = DateTime.parse(expiryDate);
    return DateTime.utc(parsed.year, parsed.month, parsed.day);
  }

  /// Whole calendar days from the pharmacy-local today until
  /// [expiryDate]: 0 when the batch expires today, 1 when it expires
  /// tomorrow (regardless of the current time of day or any DST
  /// transition in between), negative once it is expired. Computed as
  /// a difference of calendar dates, never as elapsed 24-hour periods.
  static int daysUntilExpiry(String expiryDate, {DateTime? at}) {
    final today = _utcCalendarDate(todayExpiryString(at: at));
    final expiry = _utcCalendarDate(expiryDate);
    return expiry.difference(today).inDays;
  }

  /// The lifecycle class of a batch expiring on [expiryDate], under
  /// the pharmacy-local calendar: expired ⇔ expiry date is before
  /// pharmacy-today; expiring soon ⇔ pharmacy-today <= expiry date <=
  /// pharmacy-today + [thresholdDays]; otherwise healthy.
  static BatchExpiryClass classifyExpiry(
    String expiryDate, {
    DateTime? at,
    int thresholdDays = expiringSoonThresholdDays,
  }) {
    final days = daysUntilExpiry(expiryDate, at: at);
    if (days < 0) return BatchExpiryClass.expired;
    if (days <= thresholdDays) return BatchExpiryClass.expiringSoon;
    return BatchExpiryClass.healthy;
  }

  /// [expiryDate] shifted by [days] whole calendar days, as a
  /// canonical expiry string. Used to build expiry-window bounds on
  /// the same calendar that supplies "today".
  static String expiryDatePlusDays(String expiryDate, int days) {
    final base = _utcCalendarDate(expiryDate);
    final shifted = DateTime.utc(base.year, base.month, base.day + days);
    return dateToExpiryString(shifted);
  }
}
