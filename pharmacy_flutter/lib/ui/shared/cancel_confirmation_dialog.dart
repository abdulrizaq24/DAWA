import 'package:flutter/material.dart';

import '../../core/localization/app_localizations.dart';
import 'responsive.dart';

/// Shared confirmation dialog for destructive cancellations (prescription
/// and purchase-order cancellation, Milestone 1 Item 4).
///
/// Shows [message], requires a non-empty cancellation reason, and returns
/// the trimmed reason when the user confirms — or null when the dialog is
/// dismissed. The service layer re-validates the reason and remains the
/// authoritative authorization check; this dialog is presentation only.
Future<String?> showCancelConfirmationDialog({
  required BuildContext context,
  required String title,
  required String message,
}) {
  final loc = AppLocalizations.of(context);
  final formKey = GlobalKey<FormState>();
  final reasonCtrl = TextEditingController();

  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: clampedDialogWidth(ctx, 400),
        child: Form(
          key: formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message),
                const SizedBox(height: 16),
                TextFormField(
                  controller: reasonCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: '${loc.t('cancellationReason')} *',
                  ),
                  validator: (v) => v == null || v.trim().isEmpty
                      ? loc.t('cancellationReasonRequired')
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(loc.t('cancel')),
        ),
        ElevatedButton(
          onPressed: () {
            if (!formKey.currentState!.validate()) return;
            Navigator.pop(ctx, reasonCtrl.text.trim());
          },
          child: Text(loc.t('confirmCancellation')),
        ),
      ],
    ),
  );
}
