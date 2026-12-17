import 'package:intl/intl.dart';

import 'pharmacy_runtime_config.dart';
import 'pharmacy_time.dart';

class AppFormatters {
  AppFormatters._();

  static final DateFormat _dateFormat = DateFormat('dd/MM/yyyy');
  static final DateFormat _dateTimeFormat = DateFormat('dd/MM/yyyy HH:mm');
  static final DateFormat _dateSqlFormat = DateFormat('yyyy-MM-dd');

  static String? _cachedCurrencyCode;
  static NumberFormat? _cachedCurrencyFormat;

  /// Formats [amount] in the pharmacy's configured currency
  /// (Completion Phase B: `pharmacies.currency`, applied through
  /// [PharmacyRuntimeConfig]). `NumberFormat.simpleCurrency` resolves
  /// the currency's symbol AND its ISO-standard number of decimal
  /// digits from `intl` (e.g. SDG and USD: 2, JPY: 0) — a change from
  /// the previous hardcoded `SDG ` symbol with forced 0 decimals.
  /// Only the label/format changes; the amount itself is never
  /// converted.
  static String currency(num amount) {
    final code = PharmacyRuntimeConfig.currencyCode;
    if (_cachedCurrencyFormat == null || _cachedCurrencyCode != code) {
      _cachedCurrencyCode = code;
      _cachedCurrencyFormat = NumberFormat.simpleCurrency(
        locale: 'en_US',
        name: code,
      );
    }
    return _cachedCurrencyFormat!.format(amount);
  }

  /// Formats the calendar date of the instant [dateTime] in the
  /// pharmacy's configured timezone.
  static String date(DateTime dateTime) {
    return _dateFormat.format(PharmacyTime.toLocal(dateTime));
  }

  /// Formats the instant [dateTime] (date + time) in the pharmacy's
  /// configured timezone.
  static String dateTime(DateTime dateTime) {
    return _dateTimeFormat.format(PharmacyTime.toLocal(dateTime));
  }

  /// Formats a pure CALENDAR date (dd/MM/yyyy) with NO timezone
  /// conversion. Use for values that are dates rather than instants —
  /// batch expiry dates above all: an expiry stored as `yyyy-MM-dd`
  /// must display as that same calendar day in every timezone, never
  /// shifted by a zone conversion.
  static String dateCalendar(DateTime dateTime) {
    return _dateFormat.format(dateTime);
  }

  /// The canonical storage format (`yyyy-MM-dd`) — used for expiry
  /// date strings; never timezone-converted.
  static String dateSql(DateTime dateTime) => _dateSqlFormat.format(dateTime);

  static String quantity(double qty) {
    if (qty == qty.roundToDouble()) {
      return qty.toInt().toString();
    }
    return qty.toStringAsFixed(2);
  }
}
