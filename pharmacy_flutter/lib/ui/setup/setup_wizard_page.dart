import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../providers/auth_provider.dart';
import '../shared/error_messages.dart';
import '../shared/language_toggle.dart';

class SetupWizardPage extends ConsumerStatefulWidget {
  const SetupWizardPage({super.key});

  @override
  ConsumerState<SetupWizardPage> createState() => _SetupWizardPageState();
}

class _SetupWizardPageState extends ConsumerState<SetupWizardPage> {
  final _formKey = GlobalKey<FormState>();

  final _pharmacyNameController = TextEditingController();
  final _licenseController = TextEditingController();
  final _addressController = TextEditingController();
  final _phoneController = TextEditingController();

  final _adminNameController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _isSubmitting = false;

  @override
  void dispose() {
    _pharmacyNameController.dispose();
    _licenseController.dispose();
    _addressController.dispose();
    _phoneController.dispose();
    _adminNameController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSubmitting = true);
    try {
      await ref
          .read(authStateProvider.notifier)
          .setupPharmacy(
            pharmacyName: _pharmacyNameController.text,
            licenseNumber: _licenseController.text.isEmpty
                ? null
                : _licenseController.text,
            address: _addressController.text.isEmpty
                ? null
                : _addressController.text,
            phone: _phoneController.text.isEmpty ? null : _phoneController.text,
            adminName: _adminNameController.text,
            adminUsername: _usernameController.text,
            adminPassword: _passwordController.text,
          );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              localizedErrorMessage(AppLocalizations.of(context), e),
            ),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final loc = AppLocalizations.of(context);
    // Phone width: the header (icon + title + language toggle) and
    // the paired field rows cannot share 360dp without squeezing
    // labels, so both stack; wider windows keep the original rows.
    final narrow = MediaQuery.sizeOf(context).width < 600;

    final headerIcon = Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: BorderRadius.circular(12),
      ),
      child: const Icon(Icons.local_pharmacy, size: 32, color: Colors.white),
    );
    final headerText = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          loc.t('setupTitle'),
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(
          loc.t('setupSubtitle'),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: AppColors.textMuted,
          ),
        ),
      ],
    );
    final licenseField = TextFormField(
      controller: _licenseController,
      decoration: InputDecoration(
        labelText: loc.t('licenseNumber'),
        prefixIcon: const Icon(Icons.badge_outlined),
      ),
    );
    final phoneField = TextFormField(
      controller: _phoneController,
      decoration: InputDecoration(
        labelText: loc.t('phone'),
        prefixIcon: const Icon(Icons.phone_outlined),
      ),
    );
    final usernameField = TextFormField(
      controller: _usernameController,
      decoration: InputDecoration(
        labelText: '${loc.t('username')} *',
        prefixIcon: const Icon(Icons.account_circle_outlined),
      ),
      validator: (v) =>
          v == null || v.trim().isEmpty ? loc.t('required') : null,
    );
    final passwordField = TextFormField(
      controller: _passwordController,
      obscureText: true,
      decoration: InputDecoration(
        labelText: '${loc.t('password')} *',
        prefixIcon: const Icon(Icons.lock_outline),
      ),
      validator: (v) =>
          v == null || v.length < 6 ? loc.t('passwordTooShort') : null,
    );

    Widget paired(Widget first, Widget second) => narrow
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [first, const SizedBox(height: 12), second],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: first),
              const SizedBox(width: 12),
              Expanded(child: second),
            ],
          );

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(narrow ? 16 : 24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 620),
            padding: EdgeInsets.all(narrow ? 20 : 32),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.06),
                  blurRadius: 20,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (narrow) ...[
                    Row(
                      children: [
                        headerIcon,
                        const SizedBox(width: 16),
                        Expanded(child: headerText),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: LanguageToggle(),
                    ),
                  ] else
                    Row(
                      children: [
                        headerIcon,
                        const SizedBox(width: 16),
                        Expanded(child: headerText),
                        const SizedBox(width: 8),
                        const LanguageToggle(),
                      ],
                    ),
                  const Divider(height: 36),
                  Text(
                    loc.t('pharmacyInfo'),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _pharmacyNameController,
                    decoration: InputDecoration(
                      labelText: '${loc.t('pharmacyName')} *',
                      prefixIcon: const Icon(Icons.storefront),
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? loc.t('required')
                        : null,
                  ),
                  const SizedBox(height: 12),
                  paired(licenseField, phoneField),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _addressController,
                    decoration: InputDecoration(
                      labelText: loc.t('address'),
                      prefixIcon: const Icon(Icons.location_on_outlined),
                    ),
                  ),
                  const Divider(height: 36),
                  Text(
                    loc.t('adminAccount'),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _adminNameController,
                    decoration: InputDecoration(
                      labelText: '${loc.t('adminFullName')} *',
                      prefixIcon: const Icon(Icons.person_outline),
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? loc.t('required')
                        : null,
                  ),
                  const SizedBox(height: 12),
                  paired(usernameField, passwordField),
                  const SizedBox(height: 28),
                  ElevatedButton(
                    onPressed: _isSubmitting ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                    child: _isSubmitting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            loc.t('completeSetup'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
