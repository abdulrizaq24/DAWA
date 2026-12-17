/// Shared conversion helpers between domain values and v2 storage values.
///
/// v2 storage (see docs review 05-v2-conversion-guide):
/// - timestamps are epoch milliseconds in INTEGER columns
/// - batch expiry dates are canonical `yyyy-MM-dd` TEXT
///
/// Money/quantity scaling lives in [ScaledValueConverter]
/// (`scaled_values.dart`): money x100, quantity x1000.
library;

/// Current time as epoch milliseconds (v2 timestamp storage).
int nowMs() => DateTime.now().millisecondsSinceEpoch;

/// Domain [DateTime] -> v2 timestamp storage (epoch milliseconds).
int dateTimeToMs(DateTime dt) => dt.millisecondsSinceEpoch;

/// V2 timestamp storage (epoch milliseconds) -> domain [DateTime] (local).
DateTime msToDateTime(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

/// Domain date -> canonical expiry string `yyyy-MM-dd`.
///
/// Lexicographic order of this format is chronological order, which FEFO
/// sorting relies on; never store a non-canonical variant.
String dateToExpiryString(DateTime d) {
  final y = d.year.toString().padLeft(4, '0');
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return '$y-$m-$day';
}

/// Canonical expiry string `yyyy-MM-dd` -> domain date (local midnight).
DateTime expiryStringToDate(String s) => DateTime.parse(s);

/// Today's date in DEVICE-local time as a canonical expiry string.
///
/// This is only the device-local primitive. Production expiry
/// classification (FEFO, expiring/expired partitions, low-stock
/// usability, batch status badges) uses
/// `PharmacyTime.todayExpiryString()`, which supplies "today" from
/// the pharmacy's configured timezone instead (Phase E3, finding
/// C-6). Do not add new production callers of this function for
/// expiry decisions.
String todayExpiryString() => dateToExpiryString(DateTime.now());
