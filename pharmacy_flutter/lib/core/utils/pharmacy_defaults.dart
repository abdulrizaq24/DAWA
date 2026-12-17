import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// Default configuration written when a fresh V2 database completes its
/// initial pharmacy setup.
class PharmacyDefaults {
  PharmacyDefaults._();

  /// IANA timezone recorded for a newly configured pharmacy when setup
  /// does not supply another valid zone. Matches the product's default
  /// country/currency configuration (Sudan / SDG in the V2 schema
  /// defaults).
  static const String timezone = 'Africa/Khartoum';

  static bool _tzDatabaseReady = false;

  static void _ensureTzDatabase() {
    if (_tzDatabaseReady) return;
    tz_data.initializeTimeZones();
    _tzDatabaseReady = true;
  }

  /// Whether [value] names a valid IANA timezone identifier.
  static bool isValidTimezone(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return false;
    _ensureTzDatabase();
    try {
      tz.getLocation(trimmed);
      return true;
    } on Object {
      return false;
    }
  }

  /// Resolves the timezone to store for a new pharmacy: [supplied],
  /// trimmed, when it is a valid IANA identifier; [timezone] when no zone
  /// was supplied. Throws [ArgumentError] when a supplied zone is not a
  /// valid IANA identifier, so a fresh database never ends up with a
  /// missing or unusable pharmacy timezone.
  static String resolveTimezone(String? supplied) {
    if (supplied == null || supplied.trim().isEmpty) return timezone;
    final trimmed = supplied.trim();
    if (!isValidTimezone(trimmed)) {
      throw ArgumentError.value(
        supplied,
        'supplied',
        'Unknown IANA timezone identifier',
      );
    }
    return trimmed;
  }
}
