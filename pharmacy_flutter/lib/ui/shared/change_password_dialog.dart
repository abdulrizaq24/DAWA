import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import 'error_messages.dart';
import 'responsive.dart';
import '../../providers/app_providers.dart';
import '../../services/user_management_service.dart';

/// Self-service "change my password" dialog, available to every signed-in
/// user. Delegates to [UserManagementService.changePassword], which
/// verifies the current password in the service layer.
Future<void> showChangePasswordDialog(
  BuildContext context,
  WidgetRef ref,
  String userId,
) {
  final loc = AppLocalizations.of(context);
  final formKey = GlobalKey<FormState>();
  final currentCtrl = TextEditingController();
  final newCtrl = TextEditingController();
  final confirmCtrl = TextEditingController();
  String? errorText;
  bool isSaving = false;

  return showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) => AlertDialog(
        title: Text(loc.t('changePassword')),
        content: SizedBox(
          width: clampedDialogWidth(ctx, 400),
          child: Form(
            key: formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (errorText != null) ...[
                    Text(
                      errorText!,
                      style: const TextStyle(
                        color: AppColors.error,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextFormField(
                    controller: currentCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: '${loc.t('currentPassword')} *',
                    ),
                    validator: (v) =>
                        v == null || v.isEmpty ? loc.t('requiredField') : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: newCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: '${loc.t('newPassword')} *',
                    ),
                    validator: (v) {
                      if (v == null || v.isEmpty) return loc.t('requiredField');
                      if (v.length < UserManagementService.minPasswordLength) {
                        return loc.t('passwordTooShort');
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: confirmCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: '${loc.t('confirmPassword')} *',
                    ),
                    validator: (v) {
                      if (v == null || v.isEmpty) return loc.t('requiredField');
                      if (v != newCtrl.text) {
                        return loc.t('passwordsDoNotMatch');
                      }
                      return null;
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: isSaving ? null : () => Navigator.pop(ctx),
            child: Text(loc.t('cancel')),
          ),
          ElevatedButton(
            onPressed: isSaving
                ? null
                : () async {
                    if (!formKey.currentState!.validate()) return;
                    setDlgState(() {
                      isSaving = true;
                      errorText = null;
                    });
                    try {
                      await ref
                          .read(userManagementServiceProvider)
                          .changePassword(
                            userId,
                            currentCtrl.text,
                            newCtrl.text,
                          );
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(loc.t('passwordChangedSuccess')),
                            backgroundColor: AppColors.primary,
                          ),
                        );
                      }
                    } catch (e) {
                      setDlgState(() {
                        isSaving = false;
                        errorText = localizedErrorMessage(loc, e);
                      });
                    }
                  },
            child: Text(loc.t('save')),
          ),
        ],
      ),
    ),
  );
}
