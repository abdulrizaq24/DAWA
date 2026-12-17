import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/password_hasher.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';
import 'authorization_service.dart';
import 'profile_photo_service.dart';

/// A user account as exposed to the management UI and callers.
///
/// Deliberately has NO password material: password hashes never leave the
/// data layer, and plaintext passwords are never stored or returned.
class ManagedUser {
  final String id;
  final String pharmacyId;
  final String name;
  final String username;
  final RoleName role;
  final bool isActive;
  final int createdAt;
  final int? lastLoginAt;

  /// Relative profile-photo path (`profile_photos/<userId>.<ext>`,
  /// Feature C), or null when the user has no photo. The photo bytes
  /// themselves live on disk, never in the database.
  final String? avatarPath;

  /// Whether the user has a sales PIN (Feature D). Only the boolean
  /// is exposed — the PIN hash never leaves the data layer.
  final bool hasSalesPin;

  const ManagedUser({
    required this.id,
    required this.pharmacyId,
    required this.name,
    required this.username,
    required this.role,
    required this.isActive,
    required this.createdAt,
    required this.lastLoginAt,
    this.avatarPath,
    this.hasSalesPin = false,
  });

  /// True when a profile photo is stored for this user.
  bool get hasPhoto => avatarPath != null;
}

/// Admin-only user management plus self-service password change.
///
/// Every management method takes the acting user's id first and requires
/// [Permission.manageUsers] (Admin) in the service layer, so the rules hold
/// even when a caller bypasses the UI. Mutations and their audit rows are
/// written in ONE database transaction: a failed operation leaves neither
/// a partial mutation nor a misleading success audit record.
class UserManagementService {
  final AppDatabase _db;
  final IAuthDao _authDao;
  final IAuditDao _auditDao;
  final PasswordHasher _hasher;
  final AuthorizationService _authz;
  final ProfilePhotoService _photoService;

  UserManagementService(
    this._db,
    this._authDao,
    this._auditDao, [
    this._hasher = const BcryptPasswordHasher(),
    ProfilePhotoService? photoService,
  ]) : _authz = AuthorizationService(_authDao),
       _photoService = photoService ?? ProfilePhotoService();

  /// Minimum accepted password length for accounts created or reset
  /// through user management. (The initial-setup wizard predates this
  /// rule; 6 characters is the product minimum from this milestone on.)
  static const int minPasswordLength = 6;

  // ---------------------------------------------------------------------
  // Queries
  // ---------------------------------------------------------------------

  Future<List<ManagedUser>> listUsers(String actorId) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageUsers,
    );
    final users = await _authDao.listUsers(actor.user.pharmacyId);
    final result = <ManagedUser>[];
    for (final user in users) {
      result.add(await _toManaged(user));
    }
    result.sort((a, b) => a.name.compareTo(b.name));
    return result;
  }

  // ---------------------------------------------------------------------
  // Management mutations (Admin only)
  // ---------------------------------------------------------------------

  Future<ManagedUser> createUser(
    String actorId, {
    required String name,
    required String username,
    required String password,
    required RoleName role,
  }) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageUsers,
    );
    final cleanName = _validateName(name);
    final cleanUsername = _validateUsername(username);
    _validatePassword(password);

    final existing = await _authDao.getUserByUsername(cleanUsername);
    if (existing != null) {
      throw const ValidationException('Username is already in use.');
    }
    final roleRow = await _authDao.getRoleByName(role);
    if (roleRow == null) {
      throw BusinessLogicException(
        'The ${role.label} role has not been configured.',
      );
    }

    final newId = UuidGenerator.v4();
    final passwordHash = _hasher.hash(password);
    final ts = nowMs();

    final created = await _db.transaction(() async {
      final user = await _authDao.insertUser(
        UsersCompanion(
          id: Value(newId),
          pharmacyId: Value(actor.user.pharmacyId),
          roleId: Value(roleRow.id),
          name: Value(cleanName),
          username: Value(cleanUsername),
          passwordHash: Value(passwordHash),
          isActive: const Value(true),
          createdAt: Value(ts),
          updatedAt: Value(ts),
        ),
      );
      await _writeAudit(
        actorId: actorId,
        pharmacyId: actor.user.pharmacyId,
        action: 'user.created',
        entityId: newId,
        newValues: {
          'name': cleanName,
          'username': cleanUsername,
          'role': role.name,
          'isActive': true,
        },
      );
      return user;
    });

    return ManagedUser(
      id: created.id,
      pharmacyId: created.pharmacyId,
      name: created.name,
      username: created.username,
      role: role,
      isActive: created.isActive,
      createdAt: created.createdAt,
      lastLoginAt: created.lastLoginAt,
      avatarPath: created.avatarPath,
      hasSalesPin: created.salesPinHash != null,
    );
  }

  Future<ManagedUser> updateUserProfile(
    String actorId,
    String targetUserId, {
    required String name,
    required String username,
  }) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageUsers,
    );
    final target = await _loadTarget(actor.user.pharmacyId, targetUserId);
    final cleanName = _validateName(name);
    final cleanUsername = _validateUsername(username);

    final existing = await _authDao.getUserByUsername(cleanUsername);
    if (existing != null && existing.id != targetUserId) {
      throw const ValidationException('Username is already in use.');
    }

    await _db.transaction(() async {
      await _authDao.updateUser(
        UsersCompanion(
          id: Value(targetUserId),
          name: Value(cleanName),
          username: Value(cleanUsername),
          updatedAt: Value(nowMs()),
        ),
      );
      await _writeAudit(
        actorId: actorId,
        pharmacyId: actor.user.pharmacyId,
        action: 'user.updated',
        entityId: targetUserId,
        oldValues: {'name': target.name, 'username': target.username},
        newValues: {'name': cleanName, 'username': cleanUsername},
      );
    });

    return _toManaged((await _authDao.getUserById(targetUserId))!);
  }

  Future<ManagedUser> setUserRole(
    String actorId,
    String targetUserId,
    RoleName newRole,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageUsers,
    );
    final target = await _loadTarget(actor.user.pharmacyId, targetUserId);

    if (targetUserId == actorId) {
      throw const BusinessLogicException('You cannot change your own role.');
    }

    final currentRoleRow = await _authDao.getRoleById(target.roleId);
    if (currentRoleRow == null) {
      throw const BusinessLogicException(
        'The target user has no assigned role.',
      );
    }
    final currentRole = currentRoleRow.name;

    if (currentRole == RoleName.admin &&
        target.isActive &&
        newRole != RoleName.admin) {
      final hasOtherAdmin = await _hasOtherActiveAdmin(
        actor.user.pharmacyId,
        targetUserId,
      );
      if (!hasOtherAdmin) {
        throw const BusinessLogicException(
          'The last active administrator cannot be demoted.',
        );
      }
    }

    if (currentRole == newRole) {
      return _toManaged(target);
    }

    final newRoleRow = await _authDao.getRoleByName(newRole);
    if (newRoleRow == null) {
      throw BusinessLogicException(
        'The ${newRole.label} role has not been configured.',
      );
    }

    await _db.transaction(() async {
      await _authDao.updateUser(
        UsersCompanion(
          id: Value(targetUserId),
          roleId: Value(newRoleRow.id),
          updatedAt: Value(nowMs()),
        ),
      );
      await _writeAudit(
        actorId: actorId,
        pharmacyId: actor.user.pharmacyId,
        action: 'user.role_changed',
        entityId: targetUserId,
        oldValues: {'role': currentRole.name},
        newValues: {'role': newRole.name},
      );
    });

    return _toManaged((await _authDao.getUserById(targetUserId))!);
  }

  Future<ManagedUser> setUserActive(
    String actorId,
    String targetUserId,
    bool active,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageUsers,
    );
    final target = await _loadTarget(actor.user.pharmacyId, targetUserId);

    if (!active) {
      if (targetUserId == actorId) {
        throw const BusinessLogicException(
          'You cannot deactivate your own account.',
        );
      }
      if (target.isActive) {
        final roleRow = await _authDao.getRoleById(target.roleId);
        if (roleRow?.name == RoleName.admin) {
          final hasOtherAdmin = await _hasOtherActiveAdmin(
            actor.user.pharmacyId,
            targetUserId,
          );
          if (!hasOtherAdmin) {
            throw const BusinessLogicException(
              'The last active administrator cannot be deactivated.',
            );
          }
        }
      }
    }

    if (target.isActive == active) {
      return _toManaged(target);
    }

    await _db.transaction(() async {
      await _authDao.updateUser(
        UsersCompanion(
          id: Value(targetUserId),
          isActive: Value(active),
          updatedAt: Value(nowMs()),
        ),
      );
      await _writeAudit(
        actorId: actorId,
        pharmacyId: actor.user.pharmacyId,
        action: active ? 'user.activated' : 'user.deactivated',
        entityId: targetUserId,
        oldValues: {'isActive': target.isActive},
        newValues: {'isActive': active},
      );
    });

    return _toManaged((await _authDao.getUserById(targetUserId))!);
  }

  Future<void> resetPassword(
    String actorId,
    String targetUserId,
    String newPassword,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageUsers,
    );
    final target = await _loadTarget(actor.user.pharmacyId, targetUserId);
    _validatePassword(newPassword);

    final passwordHash = _hasher.hash(newPassword);
    await _db.transaction(() async {
      await _authDao.updateUser(
        UsersCompanion(
          id: Value(target.id),
          passwordHash: Value(passwordHash),
          updatedAt: Value(nowMs()),
        ),
      );
      // No old/new values: credential material never enters the audit log.
      await _writeAudit(
        actorId: actorId,
        pharmacyId: actor.user.pharmacyId,
        action: 'user.password_reset',
        entityId: targetUserId,
      );
    });
  }

  // ---------------------------------------------------------------------
  // Profile photos (Feature C)
  // ---------------------------------------------------------------------

  /// Validates and stores the photo at [sourcePath] as the profile
  /// photo of [targetUserId], replacing any previous photo.
  ///
  /// Authorization mirrors sales-PIN administration: the actor must
  /// be the target user themself, or hold [Permission.manageUsers].
  /// The file write happens before the database update; if the
  /// update fails, the newly stored file is removed again so it is
  /// never orphaned. Audited as `user.photo_updated` with NO payload.
  Future<ManagedUser> setUserPhoto({
    required String actorId,
    required String targetUserId,
    required String sourcePath,
  }) async {
    final target = await _loadPhotoTarget(actorId, targetUserId);
    final relativePath = await _photoService.storePhoto(
      userId: targetUserId,
      sourcePath: sourcePath,
      previousRelativePath: target.avatarPath,
    );
    try {
      await _db.transaction(() async {
        await _authDao.updateUser(
          UsersCompanion(
            id: Value(targetUserId),
            avatarPath: Value(relativePath),
            updatedAt: Value(nowMs()),
          ),
        );
        await _writeAudit(
          actorId: actorId,
          pharmacyId: target.pharmacyId,
          action: 'user.photo_updated',
          entityId: targetUserId,
        );
      });
    } catch (_) {
      if (relativePath != target.avatarPath) {
        await _photoService.deletePhoto(relativePath);
      }
      rethrow;
    }
    return _toManaged((await _authDao.getUserById(targetUserId))!);
  }

  /// Removes the profile photo of [targetUserId]: clears the column
  /// and deletes the file. Same authorization as [setUserPhoto].
  /// Audited as `user.photo_removed` with NO payload.
  Future<ManagedUser> removeUserPhoto({
    required String actorId,
    required String targetUserId,
  }) async {
    final target = await _loadPhotoTarget(actorId, targetUserId);
    final previousPath = target.avatarPath;
    await _db.transaction(() async {
      await _authDao.updateUser(
        UsersCompanion(
          id: Value(targetUserId),
          avatarPath: const Value(null),
          updatedAt: Value(nowMs()),
        ),
      );
      await _writeAudit(
        actorId: actorId,
        pharmacyId: target.pharmacyId,
        action: 'user.photo_removed',
        entityId: targetUserId,
      );
    });
    if (previousPath != null) {
      await _photoService.deletePhoto(previousPath);
    }
    return _toManaged((await _authDao.getUserById(targetUserId))!);
  }

  /// Photo authorization: the actor must be the target user
  /// themself, or an active user with [Permission.manageUsers]; the
  /// target must belong to the actor's pharmacy (a user outside it is
  /// indistinguishable from a missing user).
  Future<User> _loadPhotoTarget(String actorId, String targetUserId) async {
    final actor = await _authDao.getUserById(actorId);
    if (actor == null) {
      throw const AuthorizationException('The acting user is unknown.');
    }
    if (actorId != targetUserId) {
      await _authz.requirePermission(actorId, Permission.manageUsers);
    }
    return _loadTarget(actor.pharmacyId, targetUserId);
  }

  // ---------------------------------------------------------------------
  // Self-service (any authenticated active user, no manageUsers needed)
  // ---------------------------------------------------------------------

  Future<void> changePassword(
    String userId,
    String currentPassword,
    String newPassword,
  ) async {
    final user = await _authDao.getUserById(userId);
    if (user == null || !user.isActive) {
      throw const AuthenticationException('Invalid username or password.');
    }
    if (!_hasher.verify(currentPassword, user.passwordHash)) {
      throw const AuthenticationException('The current password is incorrect.');
    }
    _validatePassword(newPassword);

    final passwordHash = _hasher.hash(newPassword);
    await _db.transaction(() async {
      await _authDao.updateUser(
        UsersCompanion(
          id: Value(userId),
          passwordHash: Value(passwordHash),
          updatedAt: Value(nowMs()),
        ),
      );
      // No old/new values: credential material never enters the audit log.
      await _writeAudit(
        actorId: userId,
        pharmacyId: user.pharmacyId,
        action: 'user.password_changed',
        entityId: userId,
      );
    });
  }

  // ---------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------

  Future<ManagedUser> _toManaged(User user) async {
    final roleRow = await _authDao.getRoleById(user.roleId);
    if (roleRow == null) {
      throw BusinessLogicException(
        'User ${user.username} references a missing role.',
      );
    }
    return ManagedUser(
      id: user.id,
      pharmacyId: user.pharmacyId,
      name: user.name,
      username: user.username,
      role: roleRow.name,
      isActive: user.isActive,
      createdAt: user.createdAt,
      lastLoginAt: user.lastLoginAt,
      avatarPath: user.avatarPath,
      hasSalesPin: user.salesPinHash != null,
    );
  }

  /// Loads the target user and enforces pharmacy scoping: a user outside
  /// the actor's pharmacy is indistinguishable from a missing user.
  Future<User> _loadTarget(String pharmacyId, String targetUserId) async {
    final target = await _authDao.getUserById(targetUserId);
    if (target == null || target.pharmacyId != pharmacyId) {
      throw const NotFoundException('User not found.');
    }
    return target;
  }

  Future<bool> _hasOtherActiveAdmin(
    String pharmacyId,
    String excludeUserId,
  ) async {
    final users = await _authDao.listUsers(pharmacyId);
    for (final other in users) {
      if (other.id == excludeUserId || !other.isActive) continue;
      final roleRow = await _authDao.getRoleById(other.roleId);
      if (roleRow?.name == RoleName.admin) return true;
    }
    return false;
  }

  String _validateName(String name) {
    final clean = name.trim();
    if (clean.isEmpty) {
      throw const ValidationException('User name cannot be empty.');
    }
    return clean;
  }

  String _validateUsername(String username) {
    final clean = username.trim().toLowerCase();
    if (clean.isEmpty) {
      throw const ValidationException('Username cannot be empty.');
    }
    return clean;
  }

  void _validatePassword(String password) {
    if (password.length < minPasswordLength) {
      throw const ValidationException(
        'Password must be at least $minPasswordLength characters long.',
      );
    }
  }

  Future<void> _writeAudit({
    required String actorId,
    required String pharmacyId,
    required String action,
    required String entityId,
    Map<String, Object?>? oldValues,
    Map<String, Object?>? newValues,
  }) {
    return _auditDao.insert(
      AuditLogsCompanion(
        id: Value(UuidGenerator.v4()),
        pharmacyId: Value(pharmacyId),
        actorId: Value(actorId),
        action: Value(action),
        entityType: const Value('user'),
        entityId: Value(entityId),
        oldValues: Value(oldValues == null ? null : jsonEncode(oldValues)),
        newValues: Value(newValues == null ? null : jsonEncode(newValues)),
        createdAt: Value(nowMs()),
      ),
    );
  }
}
