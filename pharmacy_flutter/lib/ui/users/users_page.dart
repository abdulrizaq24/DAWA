import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/storage_values.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/user_management_service.dart';
import '../shared/error_messages.dart';
import '../shared/responsive.dart';
import '../shared/status_badge.dart';
import '../shared/user_avatar.dart';

/// Admin-only user management page.
///
/// This page is a UI safeguard only: every operation is authorized again
/// in [UserManagementService] (Admin role required), so reaching this
/// screen is never sufficient to perform a management action.
class UsersPage extends ConsumerStatefulWidget {
  const UsersPage({super.key});

  @override
  ConsumerState<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends ConsumerState<UsersPage> {
  late Future<List<ManagedUser>> _usersFuture;

  @override
  void initState() {
    super.initState();
    _usersFuture = _load();
  }

  Future<List<ManagedUser>> _load() {
    final currentUser = ref.read(authStateProvider).currentUser;
    if (currentUser == null) return Future.value(const []);
    return ref.read(userManagementServiceProvider).listUsers(currentUser.id);
  }

  void _reload() {
    setState(() {
      _usersFuture = _load();
    });
  }

  String _roleLabel(AppLocalizations loc, RoleName role) {
    return role == RoleName.admin
        ? loc.t('roleAdmin')
        : loc.t('rolePharmacist');
  }

  void _showSuccess(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.primary),
    );
  }

  void _showError(Object error) {
    if (!mounted) return;
    final message = localizedErrorMessage(AppLocalizations.of(context), error);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.error),
    );
  }

  Future<bool> _confirm(String title, String message) async {
    final loc = AppLocalizations.of(context);
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(loc.t('cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(loc.t('confirm')),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  // ---------------------------------------------------------------------
  // Profile photos (Feature C) and sales PINs (Feature D)
  // ---------------------------------------------------------------------

  /// Opens the system file picker restricted to the photo formats
  /// the service accepts. Returns the picked file's path, or null
  /// when the user cancels (or the platform returns no path, e.g.
  /// web — the photo flow targets the desktop app).
  Future<String?> _pickPhotoPath() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png'],
      );
      if (files.isEmpty) return null;
      return files.first.path;
    } catch (_) {
      return null;
    }
  }

  /// The photo row shared by the create/edit dialogs: a preview of
  /// the pending pick (or the stored photo, or the initials
  /// fallback) plus Choose/Change and Remove actions. The actual
  /// storage happens on Save through [UserManagementService], so
  /// cancelling the dialog never touches disk.
  Widget _photoPickerRow({
    required AppLocalizations loc,
    required String displayName,
    required String? currentAvatarPath,
    required String? pickedPath,
    required bool removed,
    required VoidCallback onPick,
    required VoidCallback onRemove,
  }) {
    final Widget preview;
    if (pickedPath != null) {
      preview = CircleAvatar(
        radius: 28,
        backgroundColor: AppColors.lightEmerald,
        backgroundImage: FileImage(File(pickedPath)),
      );
    } else if (removed) {
      preview = CircleAvatar(
        radius: 28,
        backgroundColor: AppColors.lightEmerald,
        child: Text(
          displayName.isNotEmpty ? displayName[0].toUpperCase() : 'U',
          style: const TextStyle(
            color: AppColors.primary,
            fontWeight: FontWeight.bold,
            fontSize: 20,
          ),
        ),
      );
    } else {
      preview = UserAvatar(
        avatarPath: currentAvatarPath,
        name: displayName,
        radius: 28,
        backgroundColor: AppColors.lightEmerald,
        foregroundColor: AppColors.primary,
        fontSize: 20,
      );
    }
    final hasPhoto =
        pickedPath != null || (currentAvatarPath != null && !removed);
    return Row(
      children: [
        preview,
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                loc.t('profilePhoto'),
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textSecondary,
                ),
              ),
              // Wrap, not Row: Change + Remove together are wider
              // than the dialog column left beside the avatar at
              // 360dp, so Remove flows to a second line.
              Wrap(
                spacing: 4,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: onPick,
                    child: Text(
                      loc.t(hasPhoto ? 'changePhoto' : 'choosePhoto'),
                    ),
                  ),
                  if (hasPhoto)
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: onRemove,
                      child: Text(loc.t('removePhoto')),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Set/Reset sales PIN dialog (Feature D). The actor is the
  /// signed-in user: an Admin setting another user's PIN, or any
  /// user setting their OWN PIN from their own edit dialog — the
  /// service re-checks that relationship. The PIN itself is never
  /// displayed anywhere after entry and never leaves this dialog
  /// except as the service call's argument.
  void _showSetSalesPinDialog(ManagedUser user) {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final pinCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? errorText;
    bool isSaving = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(
            loc.t(user.hasSalesPin ? 'resetSalesPin' : 'setSalesPin'),
          ),
          content: SizedBox(
            width: clampedDialogWidth(ctx, 360),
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
                      key: const Key('salesPinField'),
                      controller: pinCtrl,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      decoration: InputDecoration(
                        labelText: '${loc.t('newSalesPin')} *',
                      ),
                      validator: (v) =>
                          v == null || !RegExp(r'^\d{4}$').hasMatch(v)
                          ? loc.t('salesPinInvalidFormat')
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      key: const Key('salesPinConfirmField'),
                      controller: confirmCtrl,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      decoration: InputDecoration(
                        labelText: '${loc.t('confirmSalesPin')} *',
                      ),
                      validator: (v) =>
                          v != pinCtrl.text ? loc.t('salesPinMismatch') : null,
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
                        final actorId = ref
                            .read(authStateProvider)
                            .currentUser!
                            .id;
                        await ref
                            .read(salesPinServiceProvider)
                            .setSalesPin(
                              actorId: actorId,
                              targetUserId: user.id,
                              pin: pinCtrl.text,
                            );
                        if (ctx.mounted) Navigator.pop(ctx);
                        _showSuccess(loc.t('salesPinSaved'));
                        _reload();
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

  Future<void> _removeSalesPin(ManagedUser user) async {
    final loc = AppLocalizations.of(context);
    final confirmed = await _confirm(
      loc.t('removeSalesPin'),
      loc.t('confirmRemoveSalesPin'),
    );
    if (!confirmed) return;
    try {
      final actorId = ref.read(authStateProvider).currentUser!.id;
      await ref
          .read(salesPinServiceProvider)
          .removeSalesPin(actorId: actorId, targetUserId: user.id);
      _showSuccess(loc.t('salesPinRemoved'));
      _reload();
    } catch (e) {
      _showError(e);
    }
  }

  // ---------------------------------------------------------------------
  // Dialogs
  // ---------------------------------------------------------------------

  void _showCreateUserDialog() {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final nameCtrl = TextEditingController();
    final usernameCtrl = TextEditingController();
    final passwordCtrl = TextEditingController();
    RoleName selectedRole = RoleName.pharmacist;
    String? errorText;
    bool isSaving = false;
    // Feature C: a photo picked here is stored only on Save, once
    // the new user's id exists.
    String? pickedPhotoPath;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(loc.t('createUser')),
          content: SizedBox(
            width: clampedDialogWidth(ctx, 420),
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
                    _photoPickerRow(
                      loc: loc,
                      displayName: nameCtrl.text,
                      currentAvatarPath: null,
                      pickedPath: pickedPhotoPath,
                      removed: false,
                      onPick: () async {
                        final path = await _pickPhotoPath();
                        if (path != null) {
                          setDlgState(() => pickedPhotoPath = path);
                        }
                      },
                      onRemove: () => setDlgState(() => pickedPhotoPath = null),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: nameCtrl,
                      decoration: InputDecoration(
                        labelText: '${loc.t('fullName')} *',
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? loc.t('requiredField')
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: usernameCtrl,
                      decoration: InputDecoration(
                        labelText: '${loc.t('username')} *',
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? loc.t('requiredField')
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: passwordCtrl,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: '${loc.t('password')} *',
                      ),
                      validator: (v) {
                        if (v == null || v.isEmpty) {
                          return loc.t('requiredField');
                        }
                        if (v.length <
                            UserManagementService.minPasswordLength) {
                          return loc.t('passwordTooShort');
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<RoleName>(
                      initialValue: selectedRole,
                      isExpanded: true,
                      decoration: InputDecoration(labelText: loc.t('role')),
                      items: RoleName.values.map((r) {
                        return DropdownMenuItem(
                          value: r,
                          child: Text(
                            _roleLabel(loc, r),
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }).toList(),
                      onChanged: (v) {
                        if (v != null) setDlgState(() => selectedRole = v);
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
                        final actorId = ref
                            .read(authStateProvider)
                            .currentUser!
                            .id;
                        final service = ref.read(userManagementServiceProvider);
                        final created = await service.createUser(
                          actorId,
                          name: nameCtrl.text,
                          username: usernameCtrl.text,
                          password: passwordCtrl.text,
                          role: selectedRole,
                        );
                        // Feature C: store the picked photo against
                        // the new id. A photo failure must not hide
                        // the fact that the account WAS created: the
                        // dialog closes, the list reloads, and the
                        // photo error is shown instead of success.
                        Object? photoError;
                        if (pickedPhotoPath != null) {
                          try {
                            await service.setUserPhoto(
                              actorId: actorId,
                              targetUserId: created.id,
                              sourcePath: pickedPhotoPath!,
                            );
                          } catch (e) {
                            photoError = e;
                          }
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (photoError != null) {
                          _showError(photoError);
                        } else {
                          _showSuccess(loc.t('userCreated'));
                        }
                        _reload();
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

  void _showEditUserDialog(ManagedUser user) {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final nameCtrl = TextEditingController(text: user.name);
    final usernameCtrl = TextEditingController(text: user.username);
    RoleName selectedRole = user.role;
    String? errorText;
    bool isSaving = false;
    // Feature C: pending photo change, applied on Save only.
    String? pickedPhotoPath;
    bool photoRemoved = false;
    // Feature D: the signed-in user editing their OWN account gets
    // the sales-PIN section; other accounts are managed through the
    // card's PIN actions.
    final isSelfEdit = ref.read(authStateProvider).currentUser?.id == user.id;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(loc.t('editUser')),
          content: SizedBox(
            width: clampedDialogWidth(ctx, 420),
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
                    _photoPickerRow(
                      loc: loc,
                      displayName: user.name,
                      currentAvatarPath: user.avatarPath,
                      pickedPath: pickedPhotoPath,
                      removed: photoRemoved,
                      onPick: () async {
                        final path = await _pickPhotoPath();
                        if (path != null) {
                          setDlgState(() {
                            pickedPhotoPath = path;
                            photoRemoved = false;
                          });
                        }
                      },
                      onRemove: () => setDlgState(() {
                        pickedPhotoPath = null;
                        photoRemoved = true;
                      }),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: nameCtrl,
                      decoration: InputDecoration(
                        labelText: '${loc.t('fullName')} *',
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? loc.t('requiredField')
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: usernameCtrl,
                      decoration: InputDecoration(
                        labelText: '${loc.t('username')} *',
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? loc.t('requiredField')
                          : null,
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<RoleName>(
                      initialValue: selectedRole,
                      isExpanded: true,
                      decoration: InputDecoration(labelText: loc.t('role')),
                      items: RoleName.values.map((r) {
                        return DropdownMenuItem(
                          value: r,
                          child: Text(
                            _roleLabel(loc, r),
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }).toList(),
                      onChanged: (v) {
                        if (v != null) setDlgState(() => selectedRole = v);
                      },
                    ),
                    if (isSelfEdit) ...[
                      const SizedBox(height: 16),
                      const Divider(),
                      Row(
                        children: [
                          const Icon(
                            Icons.pin_outlined,
                            size: 18,
                            color: AppColors.textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${loc.t('salesPin')}: '
                              '${loc.t(user.hasSalesPin ? 'salesPinActive' : 'salesPinNotSet')}',
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                            ),
                            onPressed: () => _showSetSalesPinDialog(user),
                            child: Text(
                              loc.t(
                                user.hasSalesPin
                                    ? 'resetSalesPin'
                                    : 'setSalesPin',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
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
                      final roleChanged = selectedRole != user.role;
                      if (roleChanged) {
                        final confirmed = await _confirm(
                          loc.t('editUser'),
                          loc.t('confirmRoleChange'),
                        );
                        if (!confirmed) return;
                      }
                      setDlgState(() {
                        isSaving = true;
                        errorText = null;
                      });
                      try {
                        final actorId = ref
                            .read(authStateProvider)
                            .currentUser!
                            .id;
                        final service = ref.read(userManagementServiceProvider);
                        await service.updateUserProfile(
                          actorId,
                          user.id,
                          name: nameCtrl.text,
                          username: usernameCtrl.text,
                        );
                        if (roleChanged) {
                          await service.setUserRole(
                            actorId,
                            user.id,
                            selectedRole,
                          );
                        }
                        // Feature C: apply the pending photo change
                        // (a fresh pick wins over a removal).
                        if (pickedPhotoPath != null) {
                          await service.setUserPhoto(
                            actorId: actorId,
                            targetUserId: user.id,
                            sourcePath: pickedPhotoPath!,
                          );
                        } else if (photoRemoved && user.avatarPath != null) {
                          await service.removeUserPhoto(
                            actorId: actorId,
                            targetUserId: user.id,
                          );
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        _showSuccess(
                          roleChanged
                              ? loc.t('userRoleChanged')
                              : loc.t('userUpdated'),
                        );
                        _reload();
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

  void _showResetPasswordDialog(ManagedUser user) {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final passwordCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? errorText;
    bool isSaving = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text('${loc.t('resetPassword')}: ${user.name}'),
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
                      controller: passwordCtrl,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: '${loc.t('newPassword')} *',
                      ),
                      validator: (v) {
                        if (v == null || v.isEmpty) {
                          return loc.t('requiredField');
                        }
                        if (v.length <
                            UserManagementService.minPasswordLength) {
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
                        if (v == null || v.isEmpty) {
                          return loc.t('requiredField');
                        }
                        if (v != passwordCtrl.text) {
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
                        final actorId = ref
                            .read(authStateProvider)
                            .currentUser!
                            .id;
                        await ref
                            .read(userManagementServiceProvider)
                            .resetPassword(actorId, user.id, passwordCtrl.text);
                        if (ctx.mounted) Navigator.pop(ctx);
                        _showSuccess(loc.t('passwordResetSuccess'));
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

  Future<void> _toggleActive(ManagedUser user) async {
    final loc = AppLocalizations.of(context);
    final actorId = ref.read(authStateProvider).currentUser!.id;
    try {
      if (user.isActive) {
        final confirmed = await _confirm(
          loc.t('deactivate'),
          loc.t('confirmDeactivateUser'),
        );
        if (!confirmed) return;
        await ref
            .read(userManagementServiceProvider)
            .setUserActive(actorId, user.id, false);
        _showSuccess(loc.t('userDeactivated'));
      } else {
        final confirmed = await _confirm(
          loc.t('activate'),
          loc.t('confirmActivateUser'),
        );
        if (!confirmed) return;
        await ref
            .read(userManagementServiceProvider)
            .setUserActive(actorId, user.id, true);
        _showSuccess(loc.t('userActivated'));
      }
      _reload();
    } catch (e) {
      _showError(e);
    }
  }

  // ---------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final authState = ref.watch(authStateProvider);
    final roleAsync = ref.watch(currentUserRoleProvider);
    final currentUser = authState.currentUser;

    if (roleAsync.isLoading) {
      return const Scaffold(
        backgroundColor: AppColors.posBackground,
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final role = roleAsync.valueOrNull;
    if (role != RoleName.admin) {
      return Scaffold(
        backgroundColor: AppColors.posBackground,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.lock_outline,
                size: 48,
                color: AppColors.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                loc.t('accessDenied'),
                style: const TextStyle(
                  fontSize: 15,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: Padding(
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _pageHeader(loc),
            const SizedBox(height: 20),
            Expanded(
              child: FutureBuilder<List<ManagedUser>>(
                future: _usersFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    // Phase E4 (finding F-7): the error branch gains
                    // a Retry that re-runs the stored load.
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            localizedErrorMessage(loc, snapshot.error!),
                            style: const TextStyle(color: AppColors.error),
                          ),
                          const SizedBox(height: 12),
                          ElevatedButton(
                            onPressed: _reload,
                            child: Text(loc.t('retry')),
                          ),
                        ],
                      ),
                    );
                  }
                  final users = snapshot.data ?? const [];
                  if (users.isEmpty) {
                    return Center(child: Text(loc.t('noUsersFound')));
                  }
                  return ListView.separated(
                    itemCount: users.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final user = users[index];
                      final isSelf = user.id == currentUser?.id;
                      return _userCard(loc, user, isSelf);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// C-5.11 header: emerald people tile beside the title/subtitle,
  /// with the existing Create User action at the right. Below
  /// 640 px of content width the button drops under the title block
  /// so the two never squeeze or overlap.
  Widget _pageHeader(AppLocalizations loc) {
    final createButton = ElevatedButton.icon(
      icon: const Icon(Icons.person_add_outlined),
      label: Text(loc.t('createUser')),
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
      onPressed: _showCreateUserDialog,
    );
    final titleBlock = Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(
            Icons.people_outlined,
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
                loc.t('userManagement'),
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                loc.t('userManagementSubtitle'),
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 640) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [titleBlock, const SizedBox(height: 12), createButton],
          );
        }
        return Row(
          children: [
            Expanded(child: titleBlock),
            const SizedBox(width: 16),
            createButton,
          ],
        );
      },
    );
  }

  /// C-5.11 user card: identity (avatar initial, name, @username •
  /// last login), role + status badges, and the three existing
  /// account actions. At 760 px or more of card width everything
  /// sits on one row; below that the badges and actions move to a
  /// second row so nothing squeezes or overflows on narrow windows.
  Widget _userCard(AppLocalizations loc, ManagedUser user, bool isSelf) {
    final identity = Row(
      children: [
        // Feature C: profile photo when stored, initial otherwise.
        UserAvatar(
          avatarPath: user.avatarPath,
          name: user.name,
          radius: 24,
          backgroundColor: AppColors.lightEmerald,
          foregroundColor: AppColors.primary,
          fontSize: 18,
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                user.name,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                '@${user.username} • ${loc.t('lastLogin')}: '
                '${user.lastLoginAt == null ? loc.t('neverLoggedIn') : AppFormatters.dateTime(msToDateTime(user.lastLoginAt!))}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 2),
              // Feature D: PIN presence only — never the PIN itself
              // or its hash.
              Text(
                '${loc.t('salesPin')}: '
                '${loc.t(user.hasSalesPin ? 'salesPinActive' : 'salesPinNotSet')}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    final badges = Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        StatusBadge.info(_roleLabel(loc, user.role)),
        if (user.isActive)
          StatusBadge.success(loc.t('active'))
        else
          // C-5.11: inactivity is a lifecycle state, not an error —
          // the neutral grey badge (the C-5.7 patients precedent).
          // The label and the underlying account state are unchanged.
          StatusBadge(
            label: loc.t('inactive'),
            backgroundColor: AppColors.background,
            textColor: AppColors.textMuted,
          ),
      ],
    );
    final actions = Wrap(
      alignment: WrapAlignment.end,
      children: [
        // Feature D: sales-PIN administration (the service enforces
        // Admin-or-self; this page is Admin-only at the router).
        IconButton(
          icon: const Icon(Icons.pin_outlined, size: 20),
          color: AppColors.textSecondary,
          tooltip: loc.t(user.hasSalesPin ? 'resetSalesPin' : 'setSalesPin'),
          onPressed: () => _showSetSalesPinDialog(user),
        ),
        if (user.hasSalesPin)
          IconButton(
            icon: const Icon(Icons.remove_circle_outline, size: 20),
            color: AppColors.textSecondary,
            tooltip: loc.t('removeSalesPin'),
            onPressed: () => _removeSalesPin(user),
          ),
        IconButton(
          icon: const Icon(Icons.edit_outlined, size: 20),
          color: AppColors.textSecondary,
          tooltip: loc.t('editUser'),
          onPressed: () => _showEditUserDialog(user),
        ),
        IconButton(
          icon: const Icon(Icons.key_outlined, size: 20),
          color: AppColors.textSecondary,
          tooltip: loc.t('resetPassword'),
          onPressed: () => _showResetPasswordDialog(user),
        ),
        IconButton(
          icon: Icon(
            user.isActive ? Icons.block_outlined : Icons.check_circle_outline,
            size: 20,
          ),
          color: AppColors.textSecondary,
          tooltip: user.isActive ? loc.t('deactivate') : loc.t('activate'),
          // UI safeguard mirroring the service rule:
          // you cannot deactivate your own account.
          onPressed: (isSelf && user.isActive)
              ? null
              : () => _toggleActive(user),
        ),
      ],
    );
    // Phone/touch widths: every account action is a labeled
    // button — icon-only actions with hover tooltips are not
    // discoverable on a phone. Desktop cards (>=760) keep the
    // compact icon row above.
    Widget labeledAction(IconData icon, String label, VoidCallback? onPressed) {
      return Tooltip(
        message: label,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.textPrimary,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            visualDensity: VisualDensity.compact,
          ),
          icon: Icon(icon, size: 18),
          label: Text(label),
          onPressed: onPressed,
        ),
      );
    }

    final labeledActions = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        labeledAction(
          Icons.pin_outlined,
          loc.t(user.hasSalesPin ? 'resetSalesPin' : 'setSalesPin'),
          () => _showSetSalesPinDialog(user),
        ),
        if (user.hasSalesPin)
          labeledAction(
            Icons.remove_circle_outline,
            loc.t('removeSalesPin'),
            () => _removeSalesPin(user),
          ),
        labeledAction(
          Icons.edit_outlined,
          loc.t('editUser'),
          () => _showEditUserDialog(user),
        ),
        labeledAction(
          Icons.key_outlined,
          loc.t('resetPassword'),
          () => _showResetPasswordDialog(user),
        ),
        labeledAction(
          user.isActive ? Icons.block_outlined : Icons.check_circle_outline,
          user.isActive ? loc.t('deactivate') : loc.t('activate'),
          // UI safeguard mirroring the service rule:
          // you cannot deactivate your own account.
          (isSelf && user.isActive) ? null : () => _toggleActive(user),
        ),
      ],
    );
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= 760) {
              return Row(
                children: [
                  Expanded(child: identity),
                  badges,
                  const SizedBox(width: 8),
                  actions,
                ],
              );
            }
            // Below desktop card width: identity, badges, then ALL
            // actions as labeled buttons wrapping onto as many
            // lines as they need — nothing hidden or icon-only.
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                identity,
                const SizedBox(height: 10),
                badges,
                const SizedBox(height: 10),
                labeledActions,
              ],
            );
          },
        ),
      ),
    );
  }
}
