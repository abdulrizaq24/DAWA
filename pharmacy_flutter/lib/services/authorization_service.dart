import '../core/errors/exceptions.dart';
import '../data/daos/auth_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';

/// Operations guarded by role-based access control in the service layer.
///
/// The matrix is intentionally small: the product ships exactly two roles
/// ([RoleName.admin] and [RoleName.pharmacist]) and no permission tables.
enum Permission {
  manageUsers,
  adjustStock,
  createPurchaseOrder,
  receiveGoods,
  dispensePrescription,
  posSale,
  viewExportReports,
  cancelPrescription,
  cancelPurchaseOrder,
  createBackup,
  manageMasterData,
  restoreBackup,
  manageSettings,
  managePatients,
  viewAuditLog,
  correctBatchExpiry,
  importBatches,
  overrideMedicinePrice,
  resetPharmacyData,
}

/// Resolves the acting user from an actor id and enforces the permission
/// matrix. Every mutating service resolves its actor through this class so
/// authorization holds even if a caller bypasses the UI entirely.
class AuthorizationService {
  final IAuthDao _authDao;

  const AuthorizationService(this._authDao);

  /// The permission matrix (Milestone: User Management & RBAC).
  ///
  /// - [Permission.manageUsers]: Admin only.
  /// - [Permission.cancelPurchaseOrder]: Admin only.
  /// - [Permission.createBackup]: Admin only (a backup file is a full
  ///   copy of the database, including user password hashes).
  /// - [Permission.restoreBackup]: Admin only (a restore replaces the
  ///   entire live database with a backup's contents).
  /// - [Permission.manageSettings]: Admin only (Completion Phase B:
  ///   pharmacy-wide profile, timezone, and currency configuration;
  ///   pharmacists may view the configuration and change only their
  ///   own language preference, which is not permission-gated here).
  /// - [Permission.manageMasterData]: Admin and Pharmacist (Completion
  ///   Phase D policy: both roles perform full operational master-data
  ///   management).
  /// - [Permission.managePatients]: Admin and Pharmacist (Completion
  ///   Phase A policy: both roles perform full operational patient
  ///   management).
  /// - [Permission.viewAuditLog]: Admin only (Completion Phase E5,
  ///   decision D-4: the audit trail is a security/management record;
  ///   even its minimized display form is restricted to administrators
  ///   and enforced in [AuditLogService], not merely hidden in the UI).
  /// - [Permission.correctBatchExpiry]: Admin only (Feature B:
  ///   correcting a stored batch expiry date rewrites the basis of
  ///   FEFO allocation and expiry classification, so it is restricted
  ///   to administrators and enforced in [InventoryService], not
  ///   merely hidden in the UI).
  /// - [Permission.importBatches]: Admin only (BD-16: inventory
  ///   mutations are Admin-only, so creating inventory batches via
  ///   the native Combined Bulk Entry is restricted to administrators
  ///   and enforced in [BulkEntryService], not merely hidden in
  ///   the UI. Medicine catalogue and category entry keeps the
  ///   [Permission.manageMasterData] policy; the receiving flow
  ///   keeps [Permission.receiveGoods].)
  /// - [Permission.overrideMedicinePrice]: Admin only (Automatic
  ///   Selling Price: a manual price override bypasses the cost-plus
  ///   formula, so setting one — or returning a medicine to automatic
  ///   pricing — is restricted to administrators and enforced in
  ///   [PricingService], not merely hidden in the UI).
  /// - [Permission.resetPharmacyData]: Admin only (Comprehensive
  ///   brief, Feature B: the operational data reset irreversibly
  ///   deletes a pharmacy's sales, prescriptions, purchases, stock
  ///   and patient records, so it is restricted to administrators
  ///   and enforced in [PharmacyResetService], not merely hidden
  ///   in the UI).
  /// - Everything else: Admin and Pharmacist.
  static const Map<Permission, Set<RoleName>> _matrix = {
    Permission.manageUsers: {RoleName.admin},
    Permission.adjustStock: {RoleName.admin, RoleName.pharmacist},
    Permission.createPurchaseOrder: {RoleName.admin, RoleName.pharmacist},
    Permission.receiveGoods: {RoleName.admin, RoleName.pharmacist},
    Permission.dispensePrescription: {RoleName.admin, RoleName.pharmacist},
    Permission.posSale: {RoleName.admin, RoleName.pharmacist},
    Permission.viewExportReports: {RoleName.admin, RoleName.pharmacist},
    Permission.cancelPrescription: {RoleName.admin, RoleName.pharmacist},
    Permission.cancelPurchaseOrder: {RoleName.admin},
    Permission.createBackup: {RoleName.admin},
    Permission.manageMasterData: {RoleName.admin, RoleName.pharmacist},
    Permission.restoreBackup: {RoleName.admin},
    Permission.manageSettings: {RoleName.admin},
    Permission.managePatients: {RoleName.admin, RoleName.pharmacist},
    Permission.viewAuditLog: {RoleName.admin},
    Permission.correctBatchExpiry: {RoleName.admin},
    Permission.importBatches: {RoleName.admin},
    Permission.overrideMedicinePrice: {RoleName.admin},
    Permission.resetPharmacyData: {RoleName.admin},
  };

  /// Pure matrix lookup, shared by [requirePermission] and unit tests.
  static bool roleCan(RoleName role, Permission permission) {
    return _matrix[permission]?.contains(role) ?? false;
  }

  /// Resolves [actorId] to the active user row and its role.
  ///
  /// Throws [AuthorizationException] when the user does not exist, is
  /// deactivated, or references a role row that no longer exists: an
  /// unauthenticated or unprivileged actor must never reach a mutation.
  Future<({User user, RoleName role})> resolveActor(String actorId) async {
    final user = await _authDao.getUserById(actorId);
    if (user == null || !user.isActive) {
      throw const AuthorizationException(
        'The acting user is unknown or inactive.',
      );
    }
    final role = await _authDao.getRoleById(user.roleId);
    if (role == null) {
      throw const AuthorizationException(
        'The acting user has no assigned role.',
      );
    }
    return (user: user, role: role.name);
  }

  /// Resolves the actor and verifies [permission] for its role.
  ///
  /// Returns the resolved actor on success; throws [AuthorizationException]
  /// when the actor is unknown/inactive or its role lacks the permission.
  Future<({User user, RoleName role})> requirePermission(
    String actorId,
    Permission permission,
  ) async {
    final actor = await resolveActor(actorId);
    if (!roleCan(actor.role, permission)) {
      throw AuthorizationException(
        'Role ${actor.role.label} is not permitted to perform this '
        'operation.',
      );
    }
    return actor;
  }
}
