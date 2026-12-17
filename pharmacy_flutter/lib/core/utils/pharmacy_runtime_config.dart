import 'package:flutter/foundation.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../data/database/database.dart';
import 'pharmacy_defaults.dart';

/// Process-wide runtime configuration derived from the pharmacy profile
/// (Completion Phase B).
///
/// The V2 schema has always stored `pharmacies.currency` and
/// `pharmacies.timezone`, but until Phase B nothing read them: currency
/// formatting was hardcoded to SDG and every date calculation used the
/// device clock's zone. This holder is the single bridge between the
/// stored profile and the runtime consumers:
///
/// - [AppFormatters.currency] formats with [currencyCode].
/// - [PharmacyTime] computes business-day boundaries in [location] and
///   the date formatters render instants in [location].
///
/// [apply] is called whenever the pharmacy row becomes known (startup
/// session restore, login, setup) and after every settings save, so the
/// runtime always tracks the stored profile. It NEVER throws: a missing
/// or invalid stored timezone falls back to [PharmacyDefaults.timezone]
/// and a blank currency to [defaultCurrencyCode], because a
/// configuration problem must not take the whole application down.
class PharmacyRuntimeConfig {
  PharmacyRuntimeConfig._();

  /// Currency used before any pharmacy profile has been applied.
  /// Matches the V2 schema default for `pharmacies.currency`.
  static const String defaultCurrencyCode = 'SDG';

  static String _currencyCode = defaultCurrencyCode;
  static tz.Location? _location;
  static bool _tzDatabaseReady = false;

  /// The ISO 4217 code amounts are currently labelled with. Changing
  /// this only changes labels/formatting — stored amounts are never
  /// converted.
  static String get currencyCode => _currencyCode;

  /// The pharmacy's configured IANA timezone (fallback:
  /// [PharmacyDefaults.timezone] when the profile has none or an
  /// unresolvable one).
  static tz.Location get location {
    return _location ??= _resolveLocation(null);
  }

  /// Ensures the bundled IANA timezone database is loaded. Safe to
  /// call repeatedly; also called from `main()` at startup.
  static void ensureTimeZoneDatabase() {
    if (_tzDatabaseReady) return;
    tz_data.initializeTimeZones();
    _tzDatabaseReady = true;
  }

  /// Applies a pharmacy profile row to the runtime configuration.
  static void apply(Pharmacy pharmacy) {
    final code = pharmacy.currency.trim().toUpperCase();
    _currencyCode = code.isEmpty ? defaultCurrencyCode : code;
    _location = _resolveLocation(pharmacy.timezone);
  }

  static tz.Location _resolveLocation(String? zoneId) {
    ensureTimeZoneDatabase();
    final trimmed = zoneId?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      try {
        return tz.getLocation(trimmed);
      } on Object {
        // Fall through to the schema-consistent default: a stored zone
        // the bundled database does not know must never crash startup.
      }
    }
    return tz.getLocation(PharmacyDefaults.timezone);
  }

  /// Restores the pre-profile defaults. Used by tests, which share the
  /// process-wide statics and must not leak configuration between
  /// cases.
  @visibleForTesting
  static void reset() {
    _currencyCode = defaultCurrencyCode;
    _location = null;
  }
}
