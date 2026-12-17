import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/pharmacy_defaults.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/database/database.dart';
import 'authorization_service.dart';
import 'pricing_service.dart';

/// Editable pharmacy profile fields (Completion Phase B).
///
/// Every field maps onto a `pharmacies` column — the profile fields
/// onto the original columns, [markupPercentX100] onto the Schema V4
/// pricing column. Blank optional text fields clear the stored value
/// (null), except [country] and [currency], where a blank input
/// keeps the stored value (both columns carry schema defaults and
/// are never blanked). A blank [timezone] clears the column; the
/// runtime then falls back to the default zone. A null
/// [markupPercentX100] keeps the stored markup.
class PharmacySettingsInput {
  final String name;
  final String? licenseNumber;
  final String? address;
  final String? phone;
  final String? email;
  final String? country;
  final String? currency;
  final String? timezone;
  final String? logoUrl;

  /// Default selling-price markup in hundredths of a percent
  /// (3000 = 30.00%, 1250 = 12.50%). Null keeps the stored value.
  final int? markupPercentX100;

  const PharmacySettingsInput({
    required this.name,
    this.licenseNumber,
    this.address,
    this.phone,
    this.email,
    this.country,
    this.currency,
    this.timezone,
    this.logoUrl,
    this.markupPercentX100,
  });
}

/// Read model of the pharmacy profile for the Settings page.
class PharmacyConfiguration {
  final String id;
  final String name;
  final String? licenseNumber;
  final String? address;
  final String? phone;
  final String? email;
  final String country;
  final String currency;
  final String? timezone;
  final String? logoUrl;

  /// Default selling-price markup, hundredths of a percent
  /// (3000 = 30.00%).
  final int markupPercentX100;

  const PharmacyConfiguration({
    required this.id,
    required this.name,
    required this.licenseNumber,
    required this.address,
    required this.phone,
    required this.email,
    required this.country,
    required this.currency,
    required this.timezone,
    required this.logoUrl,
    required this.markupPercentX100,
  });

  factory PharmacyConfiguration.fromRow(Pharmacy row) {
    return PharmacyConfiguration(
      id: row.id,
      name: row.name,
      licenseNumber: row.licenseNumber,
      address: row.address,
      phone: row.phone,
      email: row.email,
      country: row.country,
      currency: row.currency,
      timezone: row.timezone,
      logoUrl: row.logoUrl,
      markupPercentX100: row.markupPercentX100,
    );
  }
}

/// Pharmacy profile & configuration management (Completion Phase B).
///
/// Reads are open to any resolved ACTIVE user (pharmacists may view
/// the configuration). Mutations require [Permission.manageSettings]
/// (Admin only) and are written in ONE transaction together with
/// their audit row (`pharmacy.settings_updated`), whose payload lists
/// ONLY the fields that actually changed, as `{field: {old, new}}`.
/// A save that changes nothing is a no-op: no write, no audit row.
class SettingsService {
  final AppDatabase _db;
  final IAuthDao _authDao;
  final IAuditDao _auditDao;
  final AuthorizationService _authz;

  const SettingsService(this._db, this._authDao, this._auditDao, this._authz);

  /// Automatic Selling Price recalculation after a markup change,
  /// built from the same database/DAOs (constructor contract
  /// unchanged); it joins the settings-update transaction.
  PricingService get _pricing => PricingService(_db, _authDao, _auditDao);

  /// Curated ISO 4217 currency codes offered for the pharmacy
  /// (major world currencies plus the region's trading currencies).
  /// Validation accepts exactly these codes — a deliberately curated
  /// set, not the full ISO list, so typos cannot slip through.
  static const Set<String> supportedCurrencyCodes = {
    'AED', 'AFN', 'ALL', 'AMD', 'AOA', 'ARS', 'AUD', 'AZN',
    'BDT', 'BGN', 'BHD', 'BRL', 'CAD', 'CHF', 'CLP', 'CNY', 'COP',
    'CZK', 'DJF', 'DKK', 'DZD', 'EGP', 'ERN', 'ETB', 'EUR', 'GBP',
    'GEL', 'GHS', 'HKD', 'HUF', 'IDR', 'ILS', 'INR', 'IQD', 'IRR',
    'ISK', 'JOD', 'JPY', 'KES', 'KGS', 'KHR', 'KRW', 'KWD', 'KZT',
    'LBP', 'LKR', 'LYD', 'MAD', 'MZN', 'NGN', 'NOK', 'NPR', 'NZD',
    'OMR', 'PEN', 'PHP', 'PKR', 'PLN', 'QAR', 'RON', 'RSD', 'RUB',
    'RWF', 'SAR', 'SDG', 'SEK', 'SGD', 'SOS', 'SSP', 'SYP', 'THB',
    'TND', 'TRY', 'TWD', 'TZS', 'UAH', 'UGX', 'USD', 'UZS', 'VND',
    'XAF', 'XOF', 'YER', 'ZAR', 'ZMW',
  };

  static bool isSupportedCurrencyCode(String code) {
    return supportedCurrencyCodes.contains(code.trim().toUpperCase());
  }

  /// Returns the current pharmacy configuration. Any active user may
  /// read it; unknown/inactive actors are rejected.
  Future<PharmacyConfiguration> getConfiguration(String actorId) async {
    await _authz.resolveActor(actorId);
    final pharmacy = await _authDao.getPharmacy();
    if (pharmacy == null) {
      throw const NotFoundException('Pharmacy profile not found.');
    }
    return PharmacyConfiguration.fromRow(pharmacy);
  }

  /// Validates and applies a profile update for an Admin actor.
  ///
  /// Returns the updated pharmacy row so the caller can refresh the
  /// in-memory session snapshot and the runtime configuration.
  Future<Pharmacy> updatePharmacy(
    String actorId,
    PharmacySettingsInput input,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageSettings,
    );
    final existing = await _authDao.getPharmacy();
    if (existing == null) {
      throw const NotFoundException('Pharmacy profile not found.');
    }
    if (existing.id != actor.user.pharmacyId) {
      // Single-pharmacy product: the stored row must be the actor's
      // own pharmacy. Anything else means inconsistent seed data.
      throw const NotFoundException('Pharmacy profile not found.');
    }

    final valid = _validate(input, existing);

    final changes = <String, Map<String, Object?>>{};
    void recordChange(String field, Object? oldValue, Object? newValue) {
      if (oldValue != newValue) {
        changes[field] = {'old': oldValue, 'new': newValue};
      }
    }

    recordChange('name', existing.name, valid.name);
    recordChange('licenseNumber', existing.licenseNumber, valid.licenseNumber);
    recordChange('address', existing.address, valid.address);
    recordChange('phone', existing.phone, valid.phone);
    recordChange('email', existing.email, valid.email);
    recordChange('country', existing.country, valid.country);
    recordChange('currency', existing.currency, valid.currency);
    recordChange('timezone', existing.timezone, valid.timezone);
    recordChange('logoUrl', existing.logoUrl, valid.logoUrl);
    recordChange(
      'markupPercentX100',
      existing.markupPercentX100,
      valid.markupPercentX100,
    );

    if (changes.isEmpty) {
      return existing;
    }

    await _db.transaction(() async {
      final updated = await _authDao.updatePharmacy(
        PharmaciesCompanion(
          id: Value(existing.id),
          name: Value(valid.name),
          licenseNumber: Value(valid.licenseNumber),
          address: Value(valid.address),
          phone: Value(valid.phone),
          email: Value(valid.email),
          country: Value(valid.country),
          currency: Value(valid.currency),
          timezone: Value(valid.timezone),
          logoUrl: Value(valid.logoUrl),
          markupPercentX100: Value(valid.markupPercentX100),
          updatedAt: Value(nowMs()),
        ),
      );
      if (!updated) {
        throw const NotFoundException('Pharmacy profile not found.');
      }
      await _auditDao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(existing.id),
          actorId: Value(actorId),
          action: const Value('pharmacy.settings_updated'),
          entityType: const Value('pharmacy'),
          entityId: Value(existing.id),
          newValues: Value(jsonEncode(changes)),
          createdAt: Value(nowMs()),
        ),
      );
      // Automatic Selling Price: a markup change reprices every
      // non-override medicine from its remaining stock, inside this
      // same transaction — the settings change and the repricing
      // commit or roll back together.
      if (changes.containsKey('markupPercentX100')) {
        await _pricing.recalculateAllInTransaction(existing.id);
      }
    });

    final refreshed = await _authDao.getPharmacy();
    if (refreshed == null) {
      throw const NotFoundException('Pharmacy profile not found.');
    }
    return refreshed;
  }

  // ---------------------------------------------------------------------
  // Validation
  // ---------------------------------------------------------------------

  static final RegExp _emailPattern = RegExp(
    r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
  );
  static final RegExp _phonePattern = RegExp(r'^[0-9+\s\-()]+$');

  _ValidSettings _validate(PharmacySettingsInput input, Pharmacy existing) {
    final name = input.name.trim();
    if (name.isEmpty) {
      throw const ValidationException('Pharmacy name is required.');
    }

    final email = _blankToNull(input.email);
    if (email != null && !_emailPattern.hasMatch(email)) {
      throw const ValidationException('Pharmacy email is not valid.');
    }

    final phone = _blankToNull(input.phone);
    if (phone != null &&
        (phone.length < 6 ||
            phone.length > 20 ||
            !_phonePattern.hasMatch(phone))) {
      throw const ValidationException('Pharmacy phone number is not valid.');
    }

    final countryInput = _blankToNull(input.country);
    final country = countryInput ?? existing.country;

    final currencyInput = _blankToNull(input.currency);
    var currency = existing.currency;
    if (currencyInput != null) {
      final code = currencyInput.toUpperCase();
      if (code.length != 3 || !supportedCurrencyCodes.contains(code)) {
        throw ValidationException(
          'Currency code "$currencyInput" is not a supported ISO 4217 '
          'currency code.',
        );
      }
      currency = code;
    }

    final timezoneInput = _blankToNull(input.timezone);
    String? timezone;
    if (timezoneInput != null) {
      if (!PharmacyDefaults.isValidTimezone(timezoneInput)) {
        throw BusinessLogicException(
          'Timezone "$timezoneInput" is not a valid IANA timezone '
          'identifier.',
        );
      }
      timezone = timezoneInput;
    }

    // Markup (Automatic Selling Price): hundredths of a percent,
    // 0%–1000%. Validated here — before any write — like every other
    // field; null keeps the stored value.
    final markup = input.markupPercentX100 ?? existing.markupPercentX100;
    if (markup < 0 || markup > 100000) {
      throw const ValidationException(
        'Markup must be between 0% and 1000%.',
      );
    }

    return _ValidSettings(
      name: name,
      licenseNumber: _blankToNull(input.licenseNumber),
      address: _blankToNull(input.address),
      phone: phone,
      email: email,
      country: country,
      currency: currency,
      timezone: timezone,
      logoUrl: _blankToNull(input.logoUrl),
      markupPercentX100: markup,
    );
  }

  String? _blankToNull(String? value) {
    final clean = value?.trim();
    return (clean == null || clean.isEmpty) ? null : clean;
  }
}

/// Input after validation and normalization.
class _ValidSettings {
  final String name;
  final String? licenseNumber;
  final String? address;
  final String? phone;
  final String? email;
  final String country;
  final String currency;
  final String? timezone;
  final String? logoUrl;
  final int markupPercentX100;

  const _ValidSettings({
    required this.name,
    required this.licenseNumber,
    required this.address,
    required this.phone,
    required this.email,
    required this.country,
    required this.currency,
    required this.timezone,
    required this.logoUrl,
    required this.markupPercentX100,
  });
}
