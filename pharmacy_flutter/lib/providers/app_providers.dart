import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/daos/batch_dao.dart';
import '../data/daos/category_dao.dart';
import '../data/daos/inventory_dao.dart';
import '../data/daos/medicine_dao.dart';
import '../data/daos/patient_dao.dart';
import '../data/daos/prescription_dao.dart';
import '../data/daos/purchase_dao.dart';
import '../data/daos/report_dao.dart';
import '../data/daos/sale_dao.dart';
import '../data/daos/supplier_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';
import '../services/audit_log_service.dart';
import '../services/auth_service.dart';
import '../services/authorization_service.dart';
import '../services/backup_platform.dart';
import '../services/backup_service.dart';
import '../services/export_service.dart';
import '../services/inventory_service.dart';
import '../services/language_preference_service.dart';
import '../services/master_data_service.dart';
import '../services/bulk_entry_service.dart';
import '../services/patient_service.dart';
import '../services/pharmacy_reset_service.dart';
import '../services/pricing_service.dart';
import '../services/profile_photo_service.dart';
import '../services/sales_pin_service.dart';
import '../services/prescription_service.dart';
import '../services/purchase_service.dart';
import '../services/restore_service.dart';
import '../services/sale_service.dart';
import '../services/settings_service.dart';
import '../services/user_management_service.dart';
import 'auth_provider.dart';

// Database Singleton Provider
final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() => db.close());
  return db;
});

// DAOs
final authDaoProvider = Provider<IAuthDao>((ref) {
  return AuthDao(ref.watch(databaseProvider));
});

final categoryDaoProvider = Provider<ICategoryDao>((ref) {
  return CategoryDao(ref.watch(databaseProvider));
});

final medicineDaoProvider = Provider<IMedicineDao>((ref) {
  return MedicineDao(ref.watch(databaseProvider));
});

final batchDaoProvider = Provider<IBatchDao>((ref) {
  return BatchDao(ref.watch(databaseProvider));
});

final supplierDaoProvider = Provider<ISupplierDao>((ref) {
  return SupplierDao(ref.watch(databaseProvider));
});

final purchaseDaoProvider = Provider<IPurchaseDao>((ref) {
  return PurchaseDao(ref.watch(databaseProvider));
});

final patientDaoProvider = Provider<IPatientDao>((ref) {
  return PatientDao(ref.watch(databaseProvider));
});

final prescriptionDaoProvider = Provider<IPrescriptionDao>((ref) {
  return PrescriptionDao(ref.watch(databaseProvider));
});

final saleDaoProvider = Provider<ISaleDao>((ref) {
  return SaleDao(ref.watch(databaseProvider));
});

final inventoryDaoProvider = Provider<IInventoryDao>((ref) {
  return InventoryDao(ref.watch(databaseProvider));
});

final reportDaoProvider = Provider<IReportDao>((ref) {
  return ReportDao(ref.watch(databaseProvider));
});

final auditDaoProvider = Provider<IAuditDao>((ref) {
  return AuditDao(ref.watch(databaseProvider));
});

// Services
final authServiceProvider = Provider<IAuthService>((ref) {
  return AuthService(ref.watch(authDaoProvider));
});

final saleServiceProvider = Provider<ISaleService>((ref) {
  return SaleService(
    ref.watch(databaseProvider),
    ref.watch(saleDaoProvider),
    ref.watch(batchDaoProvider),
    ref.watch(inventoryDaoProvider),
  );
});

final purchaseServiceProvider = Provider<IPurchaseService>((ref) {
  return PurchaseService(
    ref.watch(databaseProvider),
    ref.watch(purchaseDaoProvider),
    ref.watch(batchDaoProvider),
    ref.watch(inventoryDaoProvider),
  );
});

final prescriptionServiceProvider = Provider<IPrescriptionService>((ref) {
  return PrescriptionService(
    ref.watch(databaseProvider),
    ref.watch(prescriptionDaoProvider),
    ref.watch(saleServiceProvider),
  );
});

final inventoryServiceProvider = Provider<IInventoryService>((ref) {
  return InventoryService(
    ref.watch(databaseProvider),
    ref.watch(batchDaoProvider),
    ref.watch(inventoryDaoProvider),
  );
});

final authorizationServiceProvider = Provider<AuthorizationService>((ref) {
  return AuthorizationService(ref.watch(authDaoProvider));
});

/// Audit Log Viewer read service (Phase E5). Admin-only, enforced in
/// [AuditLogService] itself via [Permission.viewAuditLog].
final auditLogServiceProvider = Provider<AuditLogService>((ref) {
  return AuditLogService(
    ref.watch(auditDaoProvider),
    ref.watch(authDaoProvider),
    ref.watch(authorizationServiceProvider),
  );
});

final backupServiceProvider = Provider<BackupService>((ref) {
  return BackupService(
    db: ref.watch(databaseProvider),
    authz: ref.watch(authorizationServiceProvider),
    auditDao: ref.watch(auditDaoProvider),
  );
});

/// Production [DatabaseReloader] for the restore swap (Milestone
/// C-2). Closing AWAITS the live instance's own `close()` first — the
/// provider's `onDispose` close is fire-and-forget and the swap must
/// not race it — and only then invalidates [databaseProvider], so the
/// whole DAO/service graph rebuilds lazily against whichever file the
/// swap leaves at the canonical path. (Invalidation triggers a second
/// `close()` on the already-closed instance via onDispose; Drift
/// tolerates that.) Reopening reads the invalidated provider, which
/// constructs a fresh [AppDatabase].
///
/// The instance performing a restore keeps its own object references
/// throughout: it uses the old database only before [closeCurrent],
/// and after [reopen] it touches only the returned instance.
class _ProviderDatabaseReloader implements DatabaseReloader {
  final Ref _ref;

  const _ProviderDatabaseReloader(this._ref);

  @override
  Future<void> closeCurrent() async {
    final current = _ref.read(databaseProvider);
    await current.close();
    _ref.invalidate(databaseProvider);
  }

  @override
  Future<AppDatabase> reopen() async {
    _ref.invalidate(databaseProvider);
    return _ref.read(databaseProvider);
  }
}

final restoreServiceProvider = Provider<RestoreService>((ref) {
  final platform = createBackupPlatform();
  return RestoreService(
    backupService: ref.watch(backupServiceProvider),
    platform: platform,
    authz: ref.watch(authorizationServiceProvider),
    auditDao: ref.watch(auditDaoProvider),
    reloader: _ProviderDatabaseReloader(ref),
    databaseDirectory: platform.applicationDocumentsPath,
  );
});

final exportServiceProvider = Provider<IExportService>((ref) {
  return ExportService(ref.watch(authorizationServiceProvider));
});

final userManagementServiceProvider = Provider<UserManagementService>((ref) {
  return UserManagementService(
    ref.watch(databaseProvider),
    ref.watch(authDaoProvider),
    ref.watch(auditDaoProvider),
  );
});

/// Profile-photo storage/validation (Feature C). The Users page and
/// the shell resolve avatar files through this single instance so
/// they share the documents-directory root.
final profilePhotoServiceProvider = Provider<ProfilePhotoService>((ref) {
  return ProfilePhotoService();
});

/// Sales-PIN administration and verification (Feature D).
final salesPinServiceProvider = Provider<SalesPinService>((ref) {
  return SalesPinService(
    ref.watch(databaseProvider),
    ref.watch(authDaoProvider),
    ref.watch(auditDaoProvider),
  );
});

final masterDataServiceProvider = Provider<MasterDataService>((ref) {
  return MasterDataService(
    ref.watch(databaseProvider),
    ref.watch(authDaoProvider),
    ref.watch(medicineDaoProvider),
    ref.watch(categoryDaoProvider),
    ref.watch(supplierDaoProvider),
    ref.watch(auditDaoProvider),
  );
});

final bulkEntryServiceProvider = Provider<BulkEntryService>((ref) {
  return BulkEntryService(
    ref.watch(databaseProvider),
    ref.watch(authDaoProvider),
    ref.watch(medicineDaoProvider),
    ref.watch(categoryDaoProvider),
    ref.watch(batchDaoProvider),
    ref.watch(inventoryDaoProvider),
    ref.watch(auditDaoProvider),
  );
});

final settingsServiceProvider = Provider<SettingsService>((ref) {
  return SettingsService(
    ref.watch(databaseProvider),
    ref.watch(authDaoProvider),
    ref.watch(auditDaoProvider),
    ref.watch(authorizationServiceProvider),
  );
});

/// Administrator pharmacy data reset (Feature B): Admin-only in the
/// service itself via [Permission.resetPharmacyData]; the mandatory
/// pre-reset backup runs through the shared [BackupService].
final pharmacyResetServiceProvider = Provider<PharmacyResetService>((ref) {
  return PharmacyResetService(
    ref.watch(databaseProvider),
    ref.watch(authorizationServiceProvider),
    ref.watch(auditDaoProvider),
    ref.watch(backupServiceProvider),
  );
});

/// Automatic Selling Price: calculation, recalculation hooks'
/// service, and the Admin manual-override actions used by the
/// Medicines page.
final pricingServiceProvider = Provider<PricingService>((ref) {
  return PricingService(
    ref.watch(databaseProvider),
    ref.watch(authDaoProvider),
    ref.watch(auditDaoProvider),
  );
});

/// Physical remaining stock per medicine (storage ×1000), summed
/// over every batch with quantity > 0 — the same stock definition
/// the pricing formula uses (expired batches included). The
/// Medicines page uses it for the "awaiting purchase cost and stock"
/// indicator; a medicine absent from the map has no remaining stock.
final medicineRemainingStockProvider =
    StreamProvider.family<Map<String, int>, String>((ref, pharmacyId) {
      final db = ref.watch(databaseProvider);
      return (db.select(db.batches)
            ..where((t) => t.pharmacyId.equals(pharmacyId)))
          .watch()
          .map((rows) {
            final totals = <String, int>{};
            for (final batch in rows) {
              if (batch.currentQuantity > 0) {
                totals[batch.medicineId] =
                    (totals[batch.medicineId] ?? 0) + batch.currentQuantity;
              }
            }
            return totals;
          });
    });

final patientServiceProvider = Provider<PatientService>((ref) {
  return PatientService(
    ref.watch(databaseProvider),
    ref.watch(authDaoProvider),
    ref.watch(patientDaoProvider),
    ref.watch(prescriptionDaoProvider),
    ref.watch(saleDaoProvider),
    ref.watch(auditDaoProvider),
  );
});

/// Active patients of the signed-in user's pharmacy, loaded through
/// [PatientService] (Completion Phase A). The prescription patient
/// picker lists ACTIVE patients only; invalidate this provider after
/// creating or (de)activating a patient to refresh it.
final activePatientsProvider = FutureProvider.autoDispose<List<Patient>>((
  ref,
) async {
  final actorId = ref.watch(authStateProvider).currentUser?.id;
  if (actorId == null) return const [];
  return ref
      .watch(patientServiceProvider)
      .listPatients(actorId, activeOnly: true);
});

/// Per-user language preferences (Completion Phase B). Wired with
/// the authorization service so the settings page's language control
/// writes only for a resolved, active actor, keyed by their own id.
final languagePreferenceServiceProvider = Provider<LanguagePreferenceService>((
  ref,
) {
  return LanguagePreferenceService(
    authz: ref.watch(authorizationServiceProvider),
  );
});

/// The current user's role, resolved from the role row referenced by the
/// signed-in user. Null while signed out, while loading, or if the role
/// row is missing. Used by the router guard and the shell navigation;
/// the service layer remains the authoritative authorization check.
final currentUserRoleProvider = FutureProvider<RoleName?>((ref) async {
  final user = ref.watch(authStateProvider).currentUser;
  if (user == null) return null;
  final role = await ref.watch(authDaoProvider).getRoleById(user.roleId);
  return role?.name;
});
