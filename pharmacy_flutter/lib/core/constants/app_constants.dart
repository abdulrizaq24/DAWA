/// The single "expiring soon" window, in calendar days (Phase E3,
/// finding C-7). A batch is classified as expiring soon when its
/// expiry date falls within today .. today + [expiringSoonThresholdDays]
/// in the pharmacy's configured timezone (see
/// `PharmacyTime.classifyExpiry`). Every calculation and label that
/// mentions the window must use this constant so the two can never
/// drift apart; the value itself (60) is the established business
/// threshold and must not change casually.
const int expiringSoonThresholdDays = 60;

class AppConstants {
  AppConstants._();

  static const String appName = 'DAWA';
  static const String appVersion = '1.0.0';

  static const String defaultCountry = 'Sudan';
  static const String defaultCurrency = 'SDG';

  static const int expiryWarningThresholdDays = 60;
  static const int expiryCriticalThresholdDays = 30;

  static const double defaultTaxRate = 0.0;
}
