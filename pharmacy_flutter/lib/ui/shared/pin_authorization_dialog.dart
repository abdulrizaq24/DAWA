import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../core/errors/exceptions.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import 'error_messages.dart';
import 'responsive.dart';

/// Shared sales-PIN authorization dialog (Feature D).
///
/// Collects the 4-digit sales PIN of the staff member authorizing a
/// sale or dispense, then runs [onAuthorize] with the entered PIN.
/// The operation itself (SaleService.createSale /
/// PrescriptionService.dispensePrescription) verifies the PIN in the
/// service layer and derives the sale's attribution from the verified
/// owner — the dialog never learns WHO the PIN belongs to.
///
/// Error handling inside the dialog:
/// - [PinLockedException]: the lockout message (with the unlock
///   time) is shown and entry is disabled — while the pharmacy is
///   locked even the correct PIN is rejected, so retrying is futile.
/// - [PinAuthorizationException]: one generic message; it never
///   reveals whether the PIN was wrong, the user inactive, or no PIN
///   matched. The field is cleared for another attempt.
/// - Any other error is rethrown to the caller (after the dialog
///   closes) so existing page-level error handling — restricted
///   medicines, stock, validation — keeps working unchanged.
///
/// Returns the operation's result, or null when the user cancels.
Future<T?> showPinAuthorizationDialog<T>(
  BuildContext context, {
  required Future<T> Function(String pin) onAuthorize,
}) async {
  final result = await showDialog<Object?>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _PinAuthorizationDialog(
      onAuthorize: (pin) async => await onAuthorize(pin),
    ),
  );
  if (result is _PinDialogError) throw result.error;
  return result as T?;
}

/// Carries a non-PIN error out of the dialog so the wrapper above
/// can rethrow it into the caller's existing error handling.
class _PinDialogError {
  final Object error;
  const _PinDialogError(this.error);
}

class _PinAuthorizationDialog extends StatefulWidget {
  final Future<Object?> Function(String pin) onAuthorize;

  const _PinAuthorizationDialog({required this.onAuthorize});

  @override
  State<_PinAuthorizationDialog> createState() =>
      _PinAuthorizationDialogState();
}

class _PinAuthorizationDialogState extends State<_PinAuthorizationDialog> {
  final _pinController = TextEditingController();
  String? _errorText;
  bool _isSubmitting = false;
  bool _locked = false;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final loc = AppLocalizations.of(context);
    final pin = _pinController.text.trim();
    if (!RegExp(r'^\d{4}$').hasMatch(pin)) {
      setState(() => _errorText = loc.t('salesPinInvalid'));
      return;
    }
    setState(() {
      _isSubmitting = true;
      _errorText = null;
    });
    try {
      final result = await widget.onAuthorize(pin);
      if (mounted) Navigator.pop(context, result);
    } on PinLockedException catch (e) {
      // Checked BEFORE PinAuthorizationException: the lockout is a
      // subclass and must keep its distinct message and behaviour.
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _locked = true;
        _pinController.clear();
        _errorText =
            '${loc.t('salesPinLocked')} '
            '${AppFormatters.dateTime(e.lockedUntil)}';
      });
    } on PinAuthorizationException {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _pinController.clear();
        _errorText = loc.t('salesPinInvalid');
      });
    } catch (e) {
      if (mounted) Navigator.pop(context, _PinDialogError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.pin_outlined, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(child: Text(loc.t('salesPinTitle'))),
        ],
      ),
      content: SizedBox(
        width: clampedDialogWidth(context, 320),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(loc.t('salesPinPrompt')),
              const SizedBox(height: 16),
              TextField(
                key: const Key('pinAuthorizationField'),
                controller: _pinController,
                enabled: !_locked && !_isSubmitting,
                obscureText: true,
                autofocus: true,
                textAlign: TextAlign.center,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(4),
                ],
                style: const TextStyle(fontSize: 24, letterSpacing: 12),
                decoration: const InputDecoration(
                  counterText: '',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) {
                  if (!_locked && !_isSubmitting) _submit();
                },
              ),
              if (_errorText != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorText!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.error, fontSize: 13),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.pop(context),
          child: Text(loc.t('cancel')),
        ),
        ElevatedButton(
          key: const Key('pinAuthorizationConfirm'),
          onPressed: (_locked || _isSubmitting) ? null : _submit,
          child: _isSubmitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(loc.t('authorizeSale')),
        ),
      ],
    );
  }
}

/// Maps a PIN-flow error to the message the dialog would have shown,
/// for callers that surface errors outside the dialog. PIN errors get
/// their dedicated safe messages; everything else defers to
/// [localizedErrorMessage].
String pinErrorMessage(AppLocalizations loc, Object error) {
  if (error is PinLockedException) {
    return '${loc.t('salesPinLocked')} '
        '${AppFormatters.dateTime(error.lockedUntil)}';
  }
  if (error is PinAuthorizationException) {
    return loc.t('salesPinInvalid');
  }
  return localizedErrorMessage(loc, error);
}
