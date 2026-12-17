import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/pharmacy_defaults.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../providers/locale_provider.dart';
import '../../services/pharmacy_reset_service.dart';
import '../../services/pricing_service.dart';
import '../../services/settings_service.dart';
import '../shared/error_messages.dart';
import '../shared/responsive.dart';

/// Curated list of common IANA timezone ids offered in the Regional
/// section dropdown. The service accepts ANY valid IANA id; when the
/// pharmacy's stored zone is not in this list it is added so the
/// saved value is always representable in the control.
const List<String> _commonTimezones = [
  'Africa/Khartoum',
  'Africa/Cairo',
  'Africa/Lagos',
  'Africa/Nairobi',
  'Africa/Johannesburg',
  'Africa/Casablanca',
  'Africa/Addis_Ababa',
  'Africa/Accra',
  'Asia/Dubai',
  'Asia/Riyadh',
  'Asia/Qatar',
  'Asia/Kuwait',
  'Asia/Baghdad',
  'Asia/Tehran',
  'Asia/Karachi',
  'Asia/Dhaka',
  'Asia/Kolkata',
  'Asia/Bangkok',
  'Asia/Jakarta',
  'Asia/Singapore',
  'Asia/Shanghai',
  'Asia/Tokyo',
  'Asia/Seoul',
  'Europe/London',
  'Europe/Paris',
  'Europe/Berlin',
  'Europe/Moscow',
  'Europe/Istanbul',
  'America/New_York',
  'America/Chicago',
  'America/Denver',
  'America/Los_Angeles',
  'America/Toronto',
  'America/Mexico_City',
  'America/Sao_Paulo',
  'Australia/Sydney',
  'Pacific/Auckland',
  'UTC',
];

/// Settings & pharmacy configuration (Completion Phase B).
///
/// Both roles can open this page. Admins edit the pharmacy-wide
/// sections (profile, regional, currency) through
/// [SettingsService], which enforces `Permission.manageSettings`
/// and audits every change; pharmacists see those sections
/// read-only. The language section is personal: it applies the
/// signed-in user's own persisted preference and is fully usable by
/// both roles.
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _nameCtrl = TextEditingController();
  final _licenseCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _countryCtrl = TextEditingController();
  final _logoUrlCtrl = TextEditingController();
  final _markupCtrl = TextEditingController();

  PharmacyConfiguration? _loaded;
  String? _currency;
  String? _timezone;
  bool _loading = true;
  String? _loadError;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _licenseCtrl.dispose();
    _addressCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _countryCtrl.dispose();
    _logoUrlCtrl.dispose();
    _markupCtrl.dispose();
    super.dispose();
  }

  String? get _actorId => ref.read(authStateProvider).currentUser?.id;

  Future<void> _load() async {
    final actorId = _actorId;
    if (actorId == null) {
      setState(() {
        _loading = false;
        _loadError = 'not-signed-in';
      });
      return;
    }
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final config = await ref
          .read(settingsServiceProvider)
          .getConfiguration(actorId);
      if (!mounted) return;
      _applyConfig(config);
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        // Only ever used as a failure flag (the build renders the
        // localized settingsLoadFailed text); storing the localized
        // message keeps raw exception text out of state entirely.
        _loadError = localizedErrorMessage(AppLocalizations.of(context), e);
      });
    }
  }

  void _applyConfig(PharmacyConfiguration config) {
    _loaded = config;
    _nameCtrl.text = config.name;
    _licenseCtrl.text = config.licenseNumber ?? '';
    _addressCtrl.text = config.address ?? '';
    _phoneCtrl.text = config.phone ?? '';
    _emailCtrl.text = config.email ?? '';
    _countryCtrl.text = config.country;
    _logoUrlCtrl.text = config.logoUrl ?? '';
    _currency = config.currency;
    // A null stored zone runs on the default zone at runtime; show
    // that effective value so what the admin sees is what applies.
    _timezone = config.timezone ?? PharmacyDefaults.timezone;
    _markupCtrl.text = PricingService.formatMarkupPercent(
      config.markupPercentX100,
    );
  }

  void _cancelEdits() {
    final loaded = _loaded;
    if (loaded == null) return;
    setState(() => _applyConfig(loaded));
  }

  Future<void> _save() async {
    final actorId = _actorId;
    if (actorId == null || _saving) return;
    final loc = AppLocalizations.of(context);
    // Markup parsing is EXACT string arithmetic (no float rounding):
    // "12.5" → 1250. An unparsable value blocks the save with a
    // localized message; the service re-validates the range.
    final markup = PricingService.parseMarkupPercent(_markupCtrl.text);
    if (markup == null || markup > 100000) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.t('markupInvalid')),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final updated = await ref
          .read(settingsServiceProvider)
          .updatePharmacy(
            actorId,
            PharmacySettingsInput(
              name: _nameCtrl.text,
              licenseNumber: _licenseCtrl.text,
              address: _addressCtrl.text,
              phone: _phoneCtrl.text,
              email: _emailCtrl.text,
              country: _countryCtrl.text,
              currency: _currency,
              timezone: _timezone,
              logoUrl: _logoUrlCtrl.text,
              markupPercentX100: markup,
            ),
          );
      if (!mounted) return;
      // Refresh the session snapshot + runtime currency/timezone so
      // the shell header, receipts and reports update immediately.
      ref.read(authStateProvider.notifier).pharmacyUpdated(updated);
      setState(() {
        _saving = false;
        _applyConfig(PharmacyConfiguration.fromRow(updated));
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.t('settingsSaved')),
          backgroundColor: AppColors.primary,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(localizedErrorMessage(AppLocalizations.of(context), e)),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _changeLanguage(Locale locale) async {
    final actorId = _actorId;
    if (actorId == null) return;
    try {
      // Authorized, per-user write first (rejects unknown/inactive
      // actors); only then apply it to the UI.
      await ref
          .read(languagePreferenceServiceProvider)
          .setOwnLanguage(actorId: actorId, locale: locale);
      if (!mounted) return;
      ref.read(localeProvider.notifier).setLocale(locale);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(localizedErrorMessage(AppLocalizations.of(context), e)),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);

    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_loadError != null || _loaded == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48, color: AppColors.error),
              const SizedBox(height: 12),
              Text(loc.t('settingsLoadFailed')),
              const SizedBox(height: 12),
              ElevatedButton(onPressed: _load, child: Text(loc.t('retry'))),
            ],
          ),
        ),
      );
    }

    // Role resolves through the roles table (the User row carries
    // no role); until it resolves, the page stays read-only.
    final isAdmin =
        ref.watch(currentUserRoleProvider).valueOrNull == RoleName.admin;
    final editable = isAdmin && !_saving;
    final currentLocale = ref.watch(localeProvider);
    final timezoneOptions = <String>{..._commonTimezones, ?_timezone}.toList()
      ..sort();
    final currencyOptions = <String>{
      ...SettingsService.supportedCurrencyCodes,
      ?_currency,
    }.toList()..sort();

    final timezoneDropdown = DropdownButtonFormField<String>(
      initialValue: _timezone,
      // C-5.10: expanded so the button fills its form width and the
      // selected value ellipsizes instead of the button sizing to
      // the widest zone name (overflowed in the two-column Regional
      // row at compact widths / large text scales). Items, value and
      // onChanged are unchanged.
      isExpanded: true,
      decoration: InputDecoration(labelText: loc.t('timezone')),
      items: timezoneOptions
          .map(
            (zone) => DropdownMenuItem(
              value: zone,
              child: Text(zone, overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: editable ? (value) => setState(() => _timezone = value) : null,
    );
    final currencyDropdown = DropdownButtonFormField<String>(
      initialValue: _currency,
      // C-5.10: expanded to fill the form width (see timezone note).
      isExpanded: true,
      decoration: InputDecoration(labelText: loc.t('currency')),
      items: currencyOptions
          .map(
            (code) => DropdownMenuItem(
              value: code,
              child: Text(code, overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: editable ? (value) => setState(() => _currency = value) : null,
    );

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: SingleChildScrollView(
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // C-5.10: one breakpoint drives the section-card panels
            // and the two-column field arrangements, so a card never
            // mixes a stacked panel with wide field rows.
            final wideLayout = constraints.maxWidth >= 900;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ---- Header --------------------------------------
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.settings_outlined,
                        color: Colors.white,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            loc.t('settings'),
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            loc.t('settingsSubtitle'),
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                if (!isAdmin)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.warningContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.lock_outline, size: 18),
                        const SizedBox(width: 8),
                        Expanded(child: Text(loc.t('settingsAdminOnlyNote'))),
                      ],
                    ),
                  ),
                if (!isAdmin) const SizedBox(height: 16),

                // ---- Pharmacy Profile -----------------------------
                _SectionCard(
                  title: loc.t('pharmacyProfile'),
                  icon: Icons.storefront_outlined,
                  wide: wideLayout,
                  children: [
                    if (wideLayout)
                      Column(
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: _field(
                                  _nameCtrl,
                                  '${loc.t('pharmacyName')} *',
                                  editable,
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: _field(
                                  _licenseCtrl,
                                  loc.t('licenseNumber'),
                                  editable,
                                ),
                              ),
                            ],
                          ),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: _field(
                                  _addressCtrl,
                                  loc.t('address'),
                                  editable,
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: _field(
                                  _phoneCtrl,
                                  loc.t('phone'),
                                  editable,
                                ),
                              ),
                            ],
                          ),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: _field(
                                  _emailCtrl,
                                  loc.t('email'),
                                  editable,
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: _field(
                                  _logoUrlCtrl,
                                  loc.t('logoUrl'),
                                  editable,
                                ),
                              ),
                            ],
                          ),
                        ],
                      )
                    else ...[
                      _field(_nameCtrl, '${loc.t('pharmacyName')} *', editable),
                      _field(_licenseCtrl, loc.t('licenseNumber'), editable),
                      _field(_addressCtrl, loc.t('address'), editable),
                      _field(_phoneCtrl, loc.t('phone'), editable),
                      _field(_emailCtrl, loc.t('email'), editable),
                      _field(_logoUrlCtrl, loc.t('logoUrl'), editable),
                    ],
                  ],
                ),
                const SizedBox(height: 16),

                // ---- Regional --------------------------------------
                _SectionCard(
                  title: loc.t('regionalSettings'),
                  icon: Icons.location_on_outlined,
                  wide: wideLayout,
                  children: [
                    if (wideLayout)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _field(
                              _countryCtrl,
                              loc.t('country'),
                              editable,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(child: timezoneDropdown),
                        ],
                      )
                    else ...[
                      _field(_countryCtrl, loc.t('country'), editable),
                      const SizedBox(height: 12),
                      timezoneDropdown,
                    ],
                  ],
                ),
                const SizedBox(height: 16),

                // ---- Currency ---------------------------------------
                _SectionCard(
                  title: loc.t('currency'),
                  icon: Icons.payments_outlined,
                  wide: wideLayout,
                  children: [
                    currencyDropdown,
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.info_outline,
                          size: 18,
                          color: AppColors.warning,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            loc.t('currencyNoConversionNote'),
                            style: const TextStyle(
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // ---- Pricing (Automatic Selling Price) --------------
                _SectionCard(
                  title: loc.t('pricingSettings'),
                  icon: Icons.local_offer_outlined,
                  wide: wideLayout,
                  children: [
                    _field(_markupCtrl, loc.t('markupPercent'), editable),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.info_outline,
                          size: 18,
                          color: AppColors.warning,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            loc.t('markupPercentHint'),
                            style: const TextStyle(
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // ---- Language (personal, both roles) ----------------
                _SectionCard(
                  title: loc.t('language'),
                  icon: Icons.translate_outlined,
                  wide: wideLayout,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _LanguageOption(
                            label: loc.t('english'),
                            selected: currentLocale.languageCode == 'en',
                            onTap: () => _changeLanguage(const Locale('en')),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _LanguageOption(
                            label: loc.t('arabic'),
                            selected: currentLocale.languageCode == 'ar',
                            onTap: () => _changeLanguage(const Locale('ar')),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      loc.t('languageNote'),
                      style: const TextStyle(color: AppColors.textSecondary),
                    ),
                  ],
                ),

                // ---- Actions (admin only) ---------------------------
                if (isAdmin) ...[
                  const SizedBox(height: 20),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: _saving ? null : _cancelEdits,
                        child: Text(loc.t('cancel')),
                      ),
                      ElevatedButton.icon(
                        onPressed: _saving ? null : _save,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                        ),
                        icon: _saving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.save, size: 18),
                        label: Text(loc.t('save')),
                      ),
                    ],
                  ),
                ],

                // ---- Danger zone: pharmacy data reset (admin) ----
                // Feature B: clearly separated from the settings form.
                // The section itself loads the live reset impact; the
                // service enforces Permission.resetPharmacyData, the
                // validated pre-reset backup, and the typed RESET
                // confirmation regardless of this UI.
                if (isAdmin && _actorId != null) ...[
                  const SizedBox(height: 24),
                  _ResetDataSection(actorId: _actorId!, wide: wideLayout),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _field(TextEditingController controller, String label, bool editable) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        controller: controller,
        enabled: editable,
        decoration: InputDecoration(labelText: label),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final bool wide;
  final List<Widget> children;

  const _SectionCard({
    required this.title,
    required this.icon,
    required this.wide,
    required this.children,
  });

  Widget _panelTile({double size = 48, double iconSize = 26}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, color: AppColors.primary, size: iconSize),
    );
  }

  @override
  Widget build(BuildContext context) {
    final titleText = Text(
      title,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
    );
    // C-5.10: the reference's tinted section panel — a soft
    // light-emerald panel carrying the section icon tile and title,
    // beside the form on wide layouts and as a strip above it on
    // narrow ones. Pure presentation; the form children are the
    // caller's unchanged widgets.
    final panel = Container(
      color: AppColors.lightEmerald,
      padding: EdgeInsets.all(wide ? 24 : 16),
      child: wide
          ? Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [_panelTile(), const SizedBox(height: 12), titleText],
            )
          : Row(
              children: [
                _panelTile(size: 40, iconSize: 22),
                const SizedBox(width: 12),
                Expanded(child: titleText),
              ],
            ),
    );
    final form = Padding(
      padding: EdgeInsets.all(wide ? 20 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
    return Card(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      child: wide
          ? IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 264, child: panel),
                  Expanded(child: form),
                ],
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [panel, form],
            ),
    );
  }
}

class _LanguageOption extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _LanguageOption({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        decoration: BoxDecoration(
          border: Border.all(
            color: selected ? AppColors.primary : AppColors.border,
            width: selected ? 2 : 1,
          ),
          borderRadius: BorderRadius.circular(10),
          color: selected ? AppColors.lightEmerald : Colors.white,
        ),
        child: Center(
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

/// Danger zone (Feature B): the administrator pharmacy data reset.
///
/// Included by the page for admins only; [PharmacyResetService]
/// enforces `Permission.resetPharmacyData` regardless. The section
/// shows the LIVE per-table impact from
/// [PharmacyResetService.getResetImpact] and gates execution behind
/// a confirmation dialog that stays disabled until the administrator
/// types `RESET` exactly. The service creates and validates a
/// pre-reset backup before deleting anything, deletes in one
/// transaction, and records the reset in the preserved audit log.
class _ResetDataSection extends ConsumerStatefulWidget {
  final String actorId;
  final bool wide;

  const _ResetDataSection({required this.actorId, required this.wide});

  @override
  ConsumerState<_ResetDataSection> createState() => _ResetDataSectionState();
}

class _ResetDataSectionState extends ConsumerState<_ResetDataSection> {
  /// Display order and localization key per reset table (the
  /// service's counts are keyed by these table names).
  static const _tableLabelKeys = <String, String>{
    'sales': 'resetTableSales',
    'sale_items': 'resetTableSaleItems',
    'sale_item_batches': 'resetTableSaleItemBatches',
    'payments': 'resetTablePayments',
    'sale_idempotency': 'resetTableSaleIdempotency',
    'prescriptions': 'resetTablePrescriptions',
    'prescription_items': 'resetTablePrescriptionItems',
    'purchases': 'resetTablePurchases',
    'purchase_items': 'resetTablePurchaseItems',
    'purchase_receipts': 'resetTablePurchaseReceipts',
    'purchase_receipt_items': 'resetTablePurchaseReceiptItems',
    'batches': 'resetTableBatches',
    'inventory_transactions': 'resetTableInventoryTransactions',
    'patients': 'resetTablePatients',
  };

  final _confirmCtrl = TextEditingController();
  PharmacyResetImpact? _impact;
  bool _loadingImpact = true;
  bool _impactFailed = false;
  bool _resetting = false;

  @override
  void initState() {
    super.initState();
    _loadImpact();
  }

  @override
  void dispose() {
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadImpact() async {
    try {
      final impact = await ref
          .read(pharmacyResetServiceProvider)
          .getResetImpact(actorId: widget.actorId);
      if (!mounted) return;
      setState(() {
        _impact = impact;
        _loadingImpact = false;
        _impactFailed = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingImpact = false;
        _impactFailed = true;
      });
    }
  }

  Future<void> _retryLoadImpact() async {
    setState(() {
      _loadingImpact = true;
      _impactFailed = false;
    });
    await _loadImpact();
  }

  Future<void> _showConfirmDialog() async {
    final loc = AppLocalizations.of(context);
    _confirmCtrl.clear();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(loc.t('resetPharmacyData')),
          content: SizedBox(
            width: clampedDialogWidth(dialogContext, 400),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(loc.t('resetConfirmPrompt')),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _confirmCtrl,
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: loc.t('resetTypeLabel'),
                    ),
                    onChanged: (_) => setDialogState(() {}),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(loc.t('cancel')),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.error,
                foregroundColor: Colors.white,
              ),
              onPressed:
                  _confirmCtrl.text == PharmacyResetService.confirmationWord
                  ? () => Navigator.of(dialogContext).pop(true)
                  : null,
              child: Text(loc.t('resetConfirmButton')),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    await _executeReset();
  }

  Future<void> _executeReset() async {
    final loc = AppLocalizations.of(context);
    setState(() => _resetting = true);
    try {
      final result = await ref
          .read(pharmacyResetServiceProvider)
          .executeReset(
            actorId: widget.actorId,
            confirmation: _confirmCtrl.text,
          );
      if (!mounted) return;
      setState(() => _resetting = false);
      _confirmCtrl.clear();
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(loc.t('resetSuccessTitle')),
          content: SizedBox(
            width: clampedDialogWidth(dialogContext, 400),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${loc.t('resetSuccessDeleted')}: ${result.totalDeleted}',
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${loc.t('resetBackupSavedAs')}: ${result.backupFileName}',
                  ),
                  const SizedBox(height: 4),
                  Text(
                    result.backupPath,
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(loc.t('close')),
            ),
          ],
        ),
      );
      if (!mounted) return;
      await _loadImpact();
    } catch (e) {
      if (!mounted) return;
      setState(() => _resetting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(localizedErrorMessage(loc, e)),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final impact = _impact;
    return _SectionCard(
      title: loc.t('resetPharmacyData'),
      icon: Icons.delete_forever_outlined,
      wide: widget.wide,
      children: [
        Text(loc.t('resetPharmacyDataDescription')),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline, size: 18, color: AppColors.warning),
            const SizedBox(width: 8),
            Expanded(child: Text(loc.t('resetBackupNote'))),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          loc.t('resetImpactTitle'),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        if (_loadingImpact)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: LinearProgressIndicator(),
          )
        else if (_impactFailed || impact == null)
          Row(
            children: [
              Expanded(child: Text(loc.t('operationFailed'))),
              TextButton(
                onPressed: _retryLoadImpact,
                child: Text(loc.t('retry')),
              ),
            ],
          )
        else ...[
          for (final entry in _tableLabelKeys.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(child: Text(loc.t(entry.value))),
                  Text('${impact[entry.key]}'),
                ],
              ),
            ),
          const Divider(),
          Row(
            children: [
              Expanded(
                child: Text(
                  loc.t('resetImpactTotal'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                '${impact.total}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        // Full-width on phones: the long localized label must never
        // overflow the card; wide layouts keep the start-aligned
        // intrinsic button.
        SizedBox(
          width: widget.wide ? null : double.infinity,
          child: ElevatedButton.icon(
            onPressed: (impact == null || _resetting)
                ? null
                : _showConfirmDialog,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.error,
              foregroundColor: Colors.white,
            ),
            icon: _resetting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.delete_forever_outlined, size: 18),
            label: Text(loc.t('resetPharmacyData')),
          ),
        ),
      ],
    );
  }
}
