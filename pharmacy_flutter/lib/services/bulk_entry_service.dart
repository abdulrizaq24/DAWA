import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/scaled_values.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/daos/batch_dao.dart';
import '../data/daos/category_dao.dart';
import '../data/daos/inventory_dao.dart';
import '../data/daos/medicine_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';
import 'authorization_service.dart';
import 'pricing_service.dart';

/// The planning outcome of one bulk-entry row. Only [ready] rows are
/// ever written by [BulkEntryService.commit]; duplicates, potential
/// duplicates, and invalid rows are reported and skipped — bulk entry
/// NEVER overwrites an existing record.
enum BulkRowStatus { ready, duplicate, potentialDuplicate, invalid }

/// One structured validation/planning issue. The UI localizes [code]
/// through the `bulkIssue.<code>` localization keys; [detail] carries
/// non-localized specifics (a matched medicine name).
class BulkIssue {
  final String code;
  final int rowIndex;
  final String? field;
  final String? detail;

  const BulkIssue(this.code, {this.rowIndex = 0, this.field, this.detail});
}

/// A reference from a medicine row to its category: either an existing
/// category of the pharmacy or a category row of the same bulk-entry
/// session (by row index).
sealed class BulkCategoryRef {
  const BulkCategoryRef();
}

final class ExistingCategoryRef extends BulkCategoryRef {
  final String categoryId;
  const ExistingCategoryRef(this.categoryId);
}

final class SessionCategoryRef extends BulkCategoryRef {
  final int rowIndex;
  const SessionCategoryRef(this.rowIndex);
}

/// A reference from a batch row to its medicine: an existing medicine,
/// a medicine row of the same session (by row index), or a free-text
/// identifier (barcode or name) resolved with the import service's
/// conservative rules.
sealed class BulkMedicineRef {
  const BulkMedicineRef();
}

final class ExistingMedicineRef extends BulkMedicineRef {
  final String medicineId;
  const ExistingMedicineRef(this.medicineId);
}

final class SessionMedicineRef extends BulkMedicineRef {
  final int rowIndex;
  const SessionMedicineRef(this.rowIndex);
}

final class IdentifierMedicineRef extends BulkMedicineRef {
  final String identifier;
  const IdentifierMedicineRef(this.identifier);
}

/// One editable category row of a bulk-entry session.
class BulkCategoryRow {
  String name;

  BulkCategoryRow({this.name = ''});

  BulkCategoryRow copy() => BulkCategoryRow(name: name);
}

/// One editable medicine row of a bulk-entry session. Numeric inputs
/// stay STRINGS until validation so excess precision is reported,
/// never silently rounded.
///
/// There is deliberately NO selling-price field (Automatic Selling
/// Price): a created medicine starts at price 0 and is priced by the
/// commit-time recalculation from the batches it receives — or stays
/// in the "awaiting purchase cost and stock" state when it receives
/// none.
class BulkMedicineRow {
  String name;
  String genericName;
  String brandName;
  String manufacturer;
  String strength;
  String dosageForm;
  String baseUnit;
  BulkCategoryRef? category;
  ControlledStatus prescriptionStatus;
  String reorderLevel;
  String barcode;
  String notes;

  BulkMedicineRow({
    this.name = '',
    this.genericName = '',
    this.brandName = '',
    this.manufacturer = '',
    this.strength = '',
    this.dosageForm = '',
    this.baseUnit = '',
    this.category,
    this.prescriptionStatus = ControlledStatus.otc,
    this.reorderLevel = '',
    this.barcode = '',
    this.notes = '',
  });

  BulkMedicineRow copy() => BulkMedicineRow(
    name: name,
    genericName: genericName,
    brandName: brandName,
    manufacturer: manufacturer,
    strength: strength,
    dosageForm: dosageForm,
    baseUnit: baseUnit,
    category: category,
    prescriptionStatus: prescriptionStatus,
    reorderLevel: reorderLevel,
    barcode: barcode,
    notes: notes,
  );
}

/// One editable inventory-batch row of a bulk-entry session.
/// [strength]/[dosageForm] are disambiguators used only when
/// [medicine] is an [IdentifierMedicineRef] (the import resolution
/// rule); expiry belongs to the batch, never to the medicine.
///
/// [totalPurchaseCost] is the TOTAL cost of the batch's whole
/// [quantity] as entered by the user (C-4.11) — NOT a unit cost.
/// [BulkEntryService.validate] derives the per-unit purchase cost
/// the database stores (see [unitPurchasePriceStorageFromTotal]);
/// the total is never written to `batches.purchasePrice`.
class BulkBatchRow {
  BulkMedicineRef? medicine;
  String strength;
  String dosageForm;
  String batchNumber;
  String quantity;
  String totalPurchaseCost;
  String expiryDate;

  BulkBatchRow({
    this.medicine,
    this.strength = '',
    this.dosageForm = '',
    this.batchNumber = '',
    this.quantity = '',
    this.totalPurchaseCost = '',
    this.expiryDate = '',
  });

  BulkBatchRow copy() => BulkBatchRow(
    medicine: medicine,
    strength: strength,
    dosageForm: dosageForm,
    batchNumber: batchNumber,
    quantity: quantity,
    totalPurchaseCost: totalPurchaseCost,
    expiryDate: expiryDate,
  );
}

/// The planning outcome of one session category row.
enum BulkCategoryRowStatus { toCreate, matchedExisting, duplicateInSession, invalid }

class BulkCategoryRowPlan {
  final int rowIndex;
  final String displayName;
  final BulkCategoryRowStatus status;
  final List<BulkIssue> issues;

  /// The normalized name this row resolves to (null when invalid).
  final String? normalizedName;

  /// The existing category id when [status] is matchedExisting.
  final String? existingId;

  const BulkCategoryRowPlan({
    required this.rowIndex,
    required this.displayName,
    required this.status,
    required this.issues,
    required this.normalizedName,
    required this.existingId,
  });
}

/// A category referenced by ready medicine rows: either matched to an
/// existing category of the pharmacy (normalization: trim + casefold,
/// the MasterDataService uniqueness rule) or planned for creation.
class BulkCategoryPlanEntry {
  final String displayName;
  final String normalizedName;
  final String? existingId;
  final bool existingIsActive;

  const BulkCategoryPlanEntry({
    required this.displayName,
    required this.normalizedName,
    this.existingId,
    this.existingIsActive = true,
  });

  bool get isExisting => existingId != null;
}

/// A validated medicine row's domain values, ready for commit.
class BulkMedicineData {
  final String name;
  final String? genericName;
  final String? brandName;
  final String? manufacturer;
  final String? strength;
  final String dosageForm;
  final String baseUnit;
  final String categoryNormalizedName;
  final ControlledStatus prescriptionStatus;
  final double reorderLevel;
  final String? barcode;
  final String? notes;

  const BulkMedicineData({
    required this.name,
    required this.genericName,
    required this.brandName,
    required this.manufacturer,
    required this.strength,
    required this.dosageForm,
    required this.baseUnit,
    required this.categoryNormalizedName,
    required this.prescriptionStatus,
    required this.reorderLevel,
    required this.barcode,
    required this.notes,
  });
}

/// The plan for one medicine row. [status] is mutable because commit
/// re-checks duplicates against fresh in-transaction reads and demotes
/// rows that became duplicates since validation.
class BulkMedicineRowPlan {
  final int rowIndex;
  final String displayName;
  BulkRowStatus status;
  final List<BulkIssue> issues;
  final BulkMedicineData? data;

  /// Set during commit when a ready row is demoted because its
  /// medicine now exists (identity match on barcode + composite, or
  /// composite alone): the existing medicine's id. Batch rows planned
  /// against this row resolve to it instead of failing.
  String? resolvedMedicineId;

  /// When this row was classified a duplicate at validation time, the
  /// existing medicine it duplicates (when the match was an existing
  /// medicine). Batch rows referencing this session row resolve to it.
  String? duplicateOfExistingId;

  /// When this row was classified a duplicate at validation time, the
  /// session medicine row it duplicates (when the match was another
  /// session row).
  int? duplicateOfSessionRow;

  BulkMedicineRowPlan({
    required this.rowIndex,
    required this.displayName,
    required this.status,
    required this.issues,
    required this.data,
  });
}

/// A validated batch row's domain values. The target medicine is
/// either an existing medicine ([existingMedicineId]) or a ready
/// medicine row of the same session ([sessionMedicineRow]).
class BulkBatchData {
  final String? existingMedicineId;
  final int? sessionMedicineRow;
  final String medicineLabel;
  final String batchNumber;
  final double quantity;

  /// The TOTAL purchase cost of the batch as entered (domain
  /// value). Exposed so previews can show the entered total next to
  /// the computed unit cost.
  final double totalPurchaseCost;

  /// The per-unit purchase cost (storage ×100) derived from
  /// [totalPurchaseCost] / [quantity] by
  /// [unitPurchasePriceStorageFromTotal]. This — never the total —
  /// is what commit writes to `batches.purchasePrice` and what the
  /// Automatic Selling Price previews consume.
  final int unitPurchasePriceStorage;
  final String expiryDate;

  const BulkBatchData({
    required this.existingMedicineId,
    required this.sessionMedicineRow,
    required this.medicineLabel,
    required this.batchNumber,
    required this.quantity,
    required this.totalPurchaseCost,
    required this.unitPurchasePriceStorage,
    required this.expiryDate,
  });
}

/// The plan for one batch row (see [BulkMedicineRowPlan] on
/// mutability).
class BulkBatchRowPlan {
  final int rowIndex;
  final String displayName;
  BulkRowStatus status;
  final List<BulkIssue> issues;
  final BulkBatchData? data;

  BulkBatchRowPlan({
    required this.rowIndex,
    required this.displayName,
    required this.status,
    required this.issues,
    required this.data,
  });
}

/// The Automatic Selling Price preview for one medicine the plan
/// touches: a ready session medicine row, or an existing medicine
/// referenced by at least one ready batch row. Computed over the
/// medicine's EXISTING batches plus the session's ready batch rows
/// for it — exactly the stock the commit would leave behind.
class BulkPricePreview {
  /// Display name of the medicine.
  final String medicineName;

  /// The session medicine row index, when this preview belongs to a
  /// medicine the session will create; null for existing medicines.
  final int? sessionMedicineRow;

  /// The existing medicine id, when this preview belongs to an
  /// existing medicine; null for session-created medicines.
  final String? existingMedicineId;

  /// True when the existing medicine carries a manual price
  /// override: bulk entry preserves that price, so no calculated
  /// price is previewed.
  final bool isOverride;

  /// The price computation over existing + session batches; null
  /// when the total remaining quantity is zero — the medicine is in
  /// the "awaiting purchase cost and stock" state.
  final PriceComputation? computation;

  const BulkPricePreview({
    required this.medicineName,
    required this.sessionMedicineRow,
    required this.existingMedicineId,
    required this.isOverride,
    required this.computation,
  });

  /// The localized "Awaiting purchase cost and stock" state: no
  /// override and no cost basis to price from.
  bool get isAwaiting => !isOverride && computation == null;
}

/// The full plan produced by [BulkEntryService.validate]. In-memory
/// only, never persisted; a plan is single-use (commit consumes it).
class BulkEntryPlan {
  final String pharmacyId;
  final String actorId;
  final List<BulkCategoryRowPlan> categoryRows;
  final List<BulkCategoryPlanEntry> categories;

  /// Price previews for the medicines this plan creates or stocks
  /// (Automatic Selling Price). Existing medicines not referenced by
  /// any row are never previewed — and never repriced by commit.
  final List<BulkPricePreview> pricePreviews;
  final List<BulkMedicineRowPlan> medicines;
  final List<BulkBatchRowPlan> batches;

  const BulkEntryPlan({
    required this.pharmacyId,
    required this.actorId,
    required this.categoryRows,
    required this.categories,
    required this.medicines,
    required this.batches,
    required this.pricePreviews,
  });

  int get totalRows => medicines.length + batches.length;

  int get readyMedicines =>
      medicines.where((r) => r.status == BulkRowStatus.ready).length;

  int get readyBatches =>
      batches.where((r) => r.status == BulkRowStatus.ready).length;

  int get categoriesToCreate => categories.where((c) => !c.isExisting).length;

  int get matchedCategories => categories.where((c) => c.isExisting).length;

  int get duplicateMedicines =>
      medicines.where((r) => r.status == BulkRowStatus.duplicate).length;

  int get potentialMedicines => medicines
      .where((r) => r.status == BulkRowStatus.potentialDuplicate)
      .length;

  int get invalidMedicines =>
      medicines.where((r) => r.status == BulkRowStatus.invalid).length;

  int get invalidBatches =>
      batches.where((r) => r.status == BulkRowStatus.invalid).length;

  int get duplicateRows =>
      medicines.where((r) => r.status == BulkRowStatus.duplicate).length +
      batches.where((r) => r.status == BulkRowStatus.duplicate).length;

  int get potentialRows =>
      medicines
          .where((r) => r.status == BulkRowStatus.potentialDuplicate)
          .length +
      batches.where((r) => r.status == BulkRowStatus.potentialDuplicate).length;

  int get invalidRows =>
      medicines.where((r) => r.status == BulkRowStatus.invalid).length +
      batches.where((r) => r.status == BulkRowStatus.invalid).length;

  /// Rows the confirm action would write (medicines + batches +
  /// categories). Zero disables the confirm button.
  int get committableCount =>
      readyMedicines + readyBatches + categoriesToCreate;
}

/// The outcome of a committed bulk entry, produced only after the
/// commit transaction succeeds. On rollback, commit throws and no
/// summary exists — counts can never describe a partial submission.
class BulkEntrySummary {
  final int totalRows;
  final int medicinesCreated;
  final int categoriesCreated;
  final int batchesCreated;
  final int duplicatesSkipped;
  final int potentialsSkipped;
  final int rejectedRows;

  const BulkEntrySummary({
    required this.totalRows,
    required this.medicinesCreated,
    required this.categoriesCreated,
    required this.batchesCreated,
    required this.duplicatesSkipped,
    required this.potentialsSkipped,
    required this.rejectedRows,
  });
}

/// Native Combined Bulk Entry.
///
/// This service replaces the removed Excel/CSV medicine importer with
/// an in-app workflow over the same proven plan-then-commit semantics:
///
/// 1. [validate] takes the session's editable rows, validates every
///    row with the exact MasterDataService rule set (exact ×100 money
///    / ×1000 quantity representability — excess precision is
///    rejected, never rounded), resolves categories by normalized
///    name (match-or-create, deduped within the session), detects
///    duplicate and potential-duplicate medicines, and resolves batch
///    rows to existing or same-session medicines. It writes NOTHING.
/// 2. [commit] re-resolves the actor and permissions
///    ([Permission.manageMasterData] for catalogue/category writes,
///    [Permission.importBatches] for batch writes — BD-16), then
///    applies the plan in ONE database transaction: categories,
///    medicines (with MasterDataService's `category.created` /
///    `medicine.created` audit payload shapes), then batches built
///    exactly as `PurchaseService.receiveGoods` builds them, each
///    with an inventory-ledger row. Any failure rolls back
///    EVERYTHING.
///
/// Duplicates and potential duplicates are always excluded from the
/// commit: bulk entry never overwrites existing data.
///
/// Automatic Selling Price: medicine rows carry no price. Created
/// medicines start at sellingPrice 0 with the override flag off, and
/// [commit] reprices every medicine that received a batch — created
/// or existing — from its full remaining stock inside the commit
/// transaction. [validate] exposes the same computation per touched
/// medicine as [BulkEntryPlan.pricePreviews].
///
/// Batch cost entry (C-4.11): batch rows carry the TOTAL purchase
/// cost of the batch's quantity; [validate] derives the per-unit
/// cost ([BulkBatchData.unitPurchasePriceStorage]) with exact
/// integer arithmetic, and only that unit cost reaches
/// `batches.purchasePrice` — in commit and in the price previews
/// alike.
class BulkEntryService {
  final AppDatabase _db;
  final IAuthDao _authDao;
  final IMedicineDao _medicineDao;
  final ICategoryDao _categoryDao;
  final IBatchDao _batchDao;
  final IInventoryDao _inventoryDao;
  final IAuditDao _auditDao;
  final AuthorizationService _authz;

  BulkEntryService(
    this._db,
    IAuthDao authDao,
    this._medicineDao,
    this._categoryDao,
    this._batchDao,
    this._inventoryDao,
    this._auditDao,
  ) : _authDao = authDao,
       _authz = AuthorizationService(authDao);

  /// Automatic Selling Price recalculation after batch creation,
  /// built from the same database/DAOs (constructor contract
  /// unchanged); it joins the commit transaction.
  PricingService get _pricing => PricingService(_db, _authDao, _auditDao);

  // ---------------------------------------------------------------------
  // Validation (write-free planning)
  // ---------------------------------------------------------------------

  /// Validates the session rows for [actorId]'s pharmacy and builds
  /// the plan. Read-only: writes nothing. Throws
  /// [AuthorizationException] when the actor is unknown or inactive.
  Future<BulkEntryPlan> validate(
    String actorId, {
    required List<BulkCategoryRow> categories,
    required List<BulkMedicineRow> medicines,
    required List<BulkBatchRow> batches,
  }) async {
    final actor = await _authz.resolveActor(actorId);
    final pharmacyId = actor.user.pharmacyId;

    // Pharmacy snapshot used for all matching. Duplicate detection
    // considers every medicine (active or not — re-creating a
    // deactivated record would corrupt its identity); batch targets
    // must be active, matching MedicineDao.getByBarcode semantics.
    final allMedicines = (await _medicineDao.getAll(
      pharmacyId,
      activeOnly: false,
    )).map((e) => e.medicine).toList();
    final allCategories = await _categoryDao.getAll(
      pharmacyId,
      activeOnly: false,
    );

    final planner = _BulkPlanner(
      pharmacyId: pharmacyId,
      existingMedicines: allMedicines,
      existingCategories: allCategories,
    );
    final categoryRowPlans = planner.planCategoryRows(categories);
    final medicinePlans = planner.planMedicines(medicines, categoryRowPlans);
    final batchPlans = await planner.planBatches(
      batches,
      medicinePlans,
      _batchesOfMedicine,
    );

    // Automatic Selling Price previews: the pharmacy's current
    // markup applied to existing + session stock, per touched
    // medicine.
    final pharmacy = await (_db.select(
      _db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingleOrNull();
    final pricePreviews = await planner.planPricePreviews(
      medicinePlans,
      batchPlans,
      _batchesOfMedicine,
      pharmacy?.markupPercentX100 ?? 3000,
    );

    return BulkEntryPlan(
      pharmacyId: pharmacyId,
      actorId: actorId,
      categoryRows: categoryRowPlans,
      categories: planner.referencedCategories(),
      medicines: medicinePlans,
      batches: batchPlans,
      pricePreviews: pricePreviews,
    );
  }

  // ---------------------------------------------------------------------
  // Commit
  // ---------------------------------------------------------------------

  /// Applies [plan] in ONE database transaction and returns the
  /// summary. Permissions are re-resolved here (never trusted from
  /// validation time): catalogue/category writes require
  /// [Permission.manageMasterData]; batch writes additionally require
  /// [Permission.importBatches] (BD-16: batch creation is Admin-only,
  /// checked BEFORE the transaction opens, so a plan an actor may not
  /// fully commit writes nothing at all). Inside the transaction,
  /// duplicates are re-checked against fresh reads — a row that
  /// became a duplicate since validation is demoted and skipped
  /// rather than written. Any other failure rolls back EVERYTHING
  /// (zero partial submission).
  Future<BulkEntrySummary> commit(String actorId, BulkEntryPlan plan) async {
    final hasCatalogueWrites =
        plan.readyMedicines > 0 || plan.categoriesToCreate > 0;
    final hasBatchWrites = plan.readyBatches > 0;

    final ({User user, RoleName role}) actor;
    if (hasCatalogueWrites) {
      actor = await _authz.requirePermission(
        actorId,
        Permission.manageMasterData,
      );
      if (hasBatchWrites) {
        await _authz.requirePermission(actorId, Permission.importBatches);
      }
    } else if (hasBatchWrites) {
      actor = await _authz.requirePermission(
        actorId,
        Permission.importBatches,
      );
    } else {
      actor = await _authz.resolveActor(actorId);
      return _summaryOf(plan, medicines: 0, categories: 0, batches: 0);
    }

    final pharmacyId = actor.user.pharmacyId;
    if (plan.pharmacyId != pharmacyId) {
      throw const AuthorizationException(
        'The bulk entry plan belongs to a different pharmacy.',
      );
    }

    var medicinesCreated = 0;
    var categoriesCreated = 0;
    var batchesCreated = 0;

    await _db.transaction(() async {
      final ts = nowMs();
      final runId = UuidGenerator.v4();

      // Fresh in-transaction snapshot for duplicate re-checks.
      final freshCategories = await _categoryDao.getAll(
        pharmacyId,
        activeOnly: false,
      );
      final categoryByNorm = {
        for (final c in freshCategories) _normalize(c.name): c,
      };
      final freshMedicines = (await _medicineDao.getAll(
        pharmacyId,
        activeOnly: false,
      )).map((e) => e.medicine).toList();
      final barcodeIndex = <String, Medicine>{};
      final compositeIndex = <String, Medicine>{};
      for (final m in freshMedicines) {
        final barcode = m.barcode?.trim();
        if (barcode != null && barcode.isNotEmpty) {
          barcodeIndex.putIfAbsent(barcode, () => m);
        }
        compositeIndex.putIfAbsent(_compositeKeyOf(m), () => m);
      }

      // Demote ready medicine rows that are no longer committable.
      final survivingRows = <BulkMedicineRowPlan>[];
      for (final row in plan.medicines) {
        if (row.status != BulkRowStatus.ready) continue;
        final data = row.data!;
        final matchedCategory = categoryByNorm[data.categoryNormalizedName];
        if (matchedCategory != null && !matchedCategory.isActive) {
          row.status = BulkRowStatus.invalid;
          row.issues.add(
            BulkIssue(
              'categoryInactive',
              rowIndex: row.rowIndex,
              field: 'category',
            ),
          );
          continue;
        }
        final barcode = data.barcode?.trim();
        final byBarcode = (barcode != null && barcode.isNotEmpty)
            ? barcodeIndex[barcode]
            : null;
        final byComposite = compositeIndex[_compositeKey(
          data.name,
          data.strength,
          data.dosageForm,
        )];
        if (byBarcode != null || byComposite != null) {
          row.status = BulkRowStatus.duplicate;
          row.issues.add(
            BulkIssue(
              'duplicateMedicine',
              rowIndex: row.rowIndex,
              detail: data.name,
            ),
          );
          // Batches planned against this row may still resolve when
          // the match is a true identity: both signals agree on one
          // medicine, or the composite alone matches. A barcode-only
          // signal is not an identity — the batch stays unresolved.
          if (byBarcode != null &&
              byComposite != null &&
              byBarcode.id == byComposite.id) {
            row.resolvedMedicineId = byBarcode.id;
          } else if (byBarcode == null && byComposite != null) {
            row.resolvedMedicineId = byComposite.id;
          }
          continue;
        }
        survivingRows.add(row);
      }

      // Create the categories the surviving rows need.
      final categoryIdByNorm = <String, String>{
        for (final entry in plan.categories)
          if (entry.existingId != null)
            entry.normalizedName: entry.existingId!,
      };
      final neededNorms = {
        for (final row in survivingRows) row.data!.categoryNormalizedName,
      };
      for (final entry in plan.categories) {
        if (entry.isExisting || !neededNorms.contains(entry.normalizedName)) {
          continue;
        }
        final alreadyThere = categoryByNorm[entry.normalizedName];
        if (alreadyThere != null) {
          categoryIdByNorm[entry.normalizedName] = alreadyThere.id;
          continue;
        }
        final newId = UuidGenerator.v4();
        await _categoryDao.insert(
          CategoriesCompanion(
            id: Value(newId),
            pharmacyId: Value(pharmacyId),
            name: Value(entry.displayName),
            description: const Value(null),
            isActive: const Value(true),
            createdAt: Value(ts),
            updatedAt: Value(ts),
          ),
        );
        await _writeAudit(
          actorId: actorId,
          pharmacyId: pharmacyId,
          action: 'category.created',
          entityType: 'category',
          entityId: newId,
          newValues: {'name': entry.displayName, 'isActive': true},
        );
        categoryIdByNorm[entry.normalizedName] = newId;
        categoriesCreated++;
      }

      // Create the medicines (MasterDataService companion + audit shape).
      final createdIdByRow = <int, String>{};
      for (final row in survivingRows) {
        final data = row.data!;
        final newId = UuidGenerator.v4();
        final created = await _medicineDao.insert(
          MedicinesCompanion(
            id: Value(newId),
            pharmacyId: Value(pharmacyId),
            categoryId: Value(categoryIdByNorm[data.categoryNormalizedName]!),
            name: Value(data.name),
            genericName: Value(data.genericName),
            brandName: Value(data.brandName),
            manufacturer: Value(data.manufacturer),
            dosageForm: Value(data.dosageForm),
            strength: Value(data.strength),
            baseUnit: Value(data.baseUnit),
            prescriptionStatus: Value(data.prescriptionStatus),
            // Automatic Selling Price: created medicines start at 0
            // (automatic, not an override); the post-batch
            // recalculation below prices the ones that received
            // batches, in this same transaction.
            sellingPrice: const Value(0),
            sellingPriceIsOverride: const Value(false),
            reorderLevel: Value(
              ScaledValueConverter.quantityToStorageExact(data.reorderLevel),
            ),
            barcode: Value(data.barcode),
            isActive: const Value(true),
            notes: Value(data.notes),
            createdAt: Value(ts),
            updatedAt: Value(ts),
          ),
        );
        await _writeAudit(
          actorId: actorId,
          pharmacyId: pharmacyId,
          action: 'medicine.created',
          entityType: 'medicine',
          entityId: newId,
          newValues: {
            'name': data.name,
            'categoryId': categoryIdByNorm[data.categoryNormalizedName],
            'prescriptionStatus': data.prescriptionStatus.name,
            'sellingPrice': 0.0,
            'reorderLevel': data.reorderLevel,
            'isActive': true,
          },
        );
        createdIdByRow[row.rowIndex] = created.id;
        medicinesCreated++;
        // Later rows/batches in this same commit see the new medicine.
        final barcode = data.barcode?.trim();
        if (barcode != null && barcode.isNotEmpty) {
          barcodeIndex.putIfAbsent(barcode, () => created);
        }
        compositeIndex.putIfAbsent(
          _compositeKey(data.name, data.strength, data.dosageForm),
          () => created,
        );
      }

      // Create the batches (receiveGoods companion construction) plus
      // one inventory-ledger row per batch.
      final medicineRowByIndex = {
        for (final r in plan.medicines) r.rowIndex: r,
      };
      final batchCache = <String, List<Batche>>{};
      final writtenBatchExpiry = <String, String>{};
      final stockedMedicineIds = <String>{};
      for (final row in plan.batches) {
        if (row.status != BulkRowStatus.ready) continue;
        final data = row.data!;
        final medicineId =
            data.existingMedicineId ??
            (data.sessionMedicineRow != null
                ? createdIdByRow[data.sessionMedicineRow] ??
                      medicineRowByIndex[data.sessionMedicineRow]
                          ?.resolvedMedicineId
                : null);
        if (medicineId == null) {
          row.status = BulkRowStatus.invalid;
          row.issues.add(
            BulkIssue(
              'medicineNotFound',
              rowIndex: row.rowIndex,
              field: 'medicine',
            ),
          );
          continue;
        }
        final existing =
            batchCache[medicineId] ??= await _batchDao
                .getBatchesForMedicine(pharmacyId, medicineId);
        String? clashExpiry;
        for (final b in existing) {
          if (b.batchNumber.trim() == data.batchNumber) {
            clashExpiry = b.expiryDate;
            break;
          }
        }
        clashExpiry ??= writtenBatchExpiry['$medicineId|${data.batchNumber}'];
        if (clashExpiry != null) {
          final sameExpiry = clashExpiry == data.expiryDate;
          row.status = sameExpiry
              ? BulkRowStatus.duplicate
              : BulkRowStatus.invalid;
          row.issues.add(
            BulkIssue(
              sameExpiry ? 'duplicateBatch' : 'batchExpiryConflict',
              rowIndex: row.rowIndex,
              field: 'batchNumber',
            ),
          );
          continue;
        }
        final batchId = UuidGenerator.v4();
        await _batchDao.insert(
          BatchesCompanion(
            id: Value(batchId),
            pharmacyId: Value(pharmacyId),
            medicineId: Value(medicineId),
            batchNumber: Value(data.batchNumber),
            expiryDate: Value(data.expiryDate),
            // The database stores the per-UNIT cost: the value
            // derived at validation time from the entered TOTAL
            // cost (C-4.11) — never the total itself.
            purchasePrice: Value(data.unitPurchasePriceStorage),
            receivedQuantity: Value(
              ScaledValueConverter.quantityToStorage(data.quantity),
            ),
            currentQuantity: Value(
              ScaledValueConverter.quantityToStorage(data.quantity),
            ),
            receivedAt: Value(ts),
            createdAt: Value(ts),
            updatedAt: Value(ts),
          ),
        );
        await _inventoryDao.recordTransaction(
          InventoryTransactionsCompanion(
            id: Value(UuidGenerator.v4()),
            pharmacyId: Value(pharmacyId),
            medicineId: Value(medicineId),
            batchId: Value(batchId),
            transactionType: const Value(InventoryTransactionType.adjustment),
            quantity: Value(
              ScaledValueConverter.quantityToStorage(data.quantity),
            ),
            referenceType: const Value(ReferenceType.other),
            referenceId: Value(runId),
            reason: const Value('Bulk entry'),
            createdById: Value(actorId),
            createdAt: Value(ts),
          ),
        );
        writtenBatchExpiry['$medicineId|${data.batchNumber}'] =
            data.expiryDate;
        batchesCreated++;
        stockedMedicineIds.add(medicineId);
      }

      // Automatic Selling Price: every medicine that received a
      // batch in this commit — session-created (whose creation price
      // is 0) and existing alike — is repriced from its full
      // remaining stock, inside this same transaction.
      // Override-flagged medicines are skipped by the service.
      for (final medicineId in stockedMedicineIds) {
        await _pricing.recalculateInTransaction(
          pharmacyId: pharmacyId,
          medicineId: medicineId,
        );
      }
    });

    return _summaryOf(
      plan,
      medicines: medicinesCreated,
      categories: categoriesCreated,
      batches: batchesCreated,
    );
  }

  BulkEntrySummary _summaryOf(
    BulkEntryPlan plan, {
    required int medicines,
    required int categories,
    required int batches,
  }) {
    return BulkEntrySummary(
      totalRows: plan.totalRows,
      medicinesCreated: medicines,
      categoriesCreated: categories,
      batchesCreated: batches,
      duplicatesSkipped: plan.duplicateRows,
      potentialsSkipped: plan.potentialRows,
      rejectedRows: plan.invalidRows,
    );
  }

  // ---------------------------------------------------------------------
  // Audit (MasterDataService's canonical helper shape)
  // ---------------------------------------------------------------------

  Future<void> _writeAudit({
    required String actorId,
    required String pharmacyId,
    required String action,
    required String entityType,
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
        entityType: Value(entityType),
        entityId: Value(entityId),
        oldValues: Value(oldValues == null ? null : jsonEncode(oldValues)),
        newValues: Value(newValues == null ? null : jsonEncode(newValues)),
        createdAt: Value(nowMs()),
      ),
    );
  }

  Future<List<Batche>> _batchesOfMedicine(
    String pharmacyId,
    String medicineId,
  ) => _batchDao.getBatchesForMedicine(pharmacyId, medicineId);
}

/// Round-half-up integer division for non-negative values:
/// floor((2n + d) / 2d), exact at the .5 boundary — the
/// PricingService convention.
int _roundHalfUpDiv(int numerator, int denominator) =>
    (2 * numerator + denominator) ~/ (2 * denominator);

/// The per-unit purchase cost (storage ×100) implied by a TOTAL
/// purchase cost for a whole batch:
///
///     unitStorage = roundHalfUp(totalStorage × 1000 / quantityStorage)
///
/// (totalStorage is ×100, quantityStorage is ×1000, so the ×1000
/// factor restores the unit price to ×100.) Computed in ONE
/// rational step on the scaled integers — no floating point, and
/// the only rounding is the single final half-up step the stored
/// ×100 precision requires (e.g. total 100.00 over quantity 3 →
/// unit 33.33; the preview shows that stored value, nothing is
/// hidden).
int unitPurchasePriceStorageFromTotal({
  required int totalCostStorage,
  required int quantityStorage,
}) => _roundHalfUpDiv(totalCostStorage * 1000, quantityStorage);

/// Display-side companion of the batch validation: the unit cost
/// (storage ×100) implied by the quantity / total-cost TEXTS as
/// currently typed, or null when the pair is not (yet) a valid cost
/// basis — blank, non-numeric, non-positive quantity, negative
/// total, or excess precision. Applies exactly the validation rules
/// of [BulkEntryService.validate], so a live unit-cost cell can
/// never disagree with the plan the service will produce.
int? tryUnitPurchasePriceStorage(String quantityText, String totalCostText) {
  final quantityResult = _numericText(quantityText);
  final totalResult = _numericText(totalCostText);
  if (quantityResult.code != null || totalResult.code != null) return null;
  final quantity = quantityResult.value;
  final total = totalResult.value;
  if (quantity == null || total == null) return null;
  if (quantity <= 0 || _quantityIssue(quantity) != null) return null;
  if (_moneyIssue(total) != null) return null;
  return unitPurchasePriceStorageFromTotal(
    totalCostStorage: ScaledValueConverter.moneyToStorageExact(total),
    quantityStorage: ScaledValueConverter.quantityToStorageExact(quantity),
  );
}

/// The shared comparison normalization: trim + casefold.
String _normalize(String value) => value.trim().toLowerCase();

/// The duplicate-detection composite key: normalized
/// name + strength + dosage form.
String _compositeKey(String name, String? strength, String dosageForm) =>
    '${_normalize(name)}\u0001${_normalize(strength ?? '')}\u0001${_normalize(dosageForm)}';

String _compositeKeyOf(Medicine medicine) =>
    _compositeKey(medicine.name, medicine.strength, medicine.dosageForm);

String? _blankToNull(String? value) {
  final clean = value?.trim();
  return (clean == null || clean.isEmpty) ? null : clean;
}

/// Parses a numeric text input: (value, null) on success,
/// (null, code) on a parse failure, (null, null) when blank.
({double? value, String? code}) _numericText(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return (value: null, code: null);
  final parsed = double.tryParse(text);
  if (parsed == null || !parsed.isFinite) {
    return (value: null, code: 'numberInvalid');
  }
  return (value: parsed, code: null);
}

/// The MasterDataService money rule as an issue code: finite (checked
/// by the caller), non-negative, exactly representable at ×100.
String? _moneyIssue(double value) {
  if (value < 0) return 'valueNegative';
  try {
    ScaledValueConverter.moneyToStorageExact(value);
  } on ExactPrecisionException {
    return 'precisionExceeded';
  } on RangeError {
    return 'numberInvalid';
  }
  return null;
}

/// The same rule for quantities at ×1000.
String? _quantityIssue(double value) {
  if (value < 0) return 'valueNegative';
  try {
    ScaledValueConverter.quantityToStorageExact(value);
  } on ExactPrecisionException {
    return 'precisionExceeded';
  } on RangeError {
    return 'numberInvalid';
  }
  return null;
}

/// Strict expiry validation: the string must be shaped `yyyy-MM-dd`
/// AND round-trip through a real calendar date (`DateTime.parse`
/// alone normalizes impossibilities like 2026-02-31 into March).
bool _isStrictExpiryDate(String value) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return false;
  final parsed = DateTime.tryParse(value);
  if (parsed == null) return false;
  return dateToExpiryString(parsed) == value;
}

/// A medicine identity used by the matching indexes: an existing
/// medicine or a ready planned row of the same session.
class _MedRef {
  final String label;
  final String? existingId;
  final int? planRowIndex;
  final String? barcode;
  final String? strength;
  final String dosageForm;

  const _MedRef({
    required this.label,
    this.existingId,
    this.planRowIndex,
    this.barcode,
    this.strength,
    required this.dosageForm,
  });
}

/// Builds the category/medicine/batch plans from session rows against
/// the pharmacy snapshot. Pure planning: no writes, no permissions —
/// commit re-checks everything that matters.
class _BulkPlanner {
  final String pharmacyId;

  // Duplicate-detection indexes (existing + ready planned rows).
  final _barcodeRefs = <String, _MedRef>{};
  final _compositeRefs = <String, _MedRef>{};
  final _nameRefs = <String, List<_MedRef>>{};

  // Batch-resolution indexes (ACTIVE existing + ready planned rows).
  final _activeBarcodeRefs = <String, List<_MedRef>>{};
  final _activeNameRefs = <String, List<_MedRef>>{};

  final _categoryEntries = <String, BulkCategoryPlanEntry>{};
  final _referencedCategoryOrder = <String>[];
  final _categoryById = <String, Category>{};
  final _medicineById = <String, Medicine>{};

  _BulkPlanner({
    required this.pharmacyId,
    required List<Medicine> existingMedicines,
    required List<Category> existingCategories,
  }) {
    for (final category in existingCategories) {
      _categoryById[category.id] = category;
      final norm = _normalize(category.name);
      _categoryEntries.putIfAbsent(
        norm,
        () => BulkCategoryPlanEntry(
          displayName: category.name,
          normalizedName: norm,
          existingId: category.id,
          existingIsActive: category.isActive,
        ),
      );
    }
    for (final medicine in existingMedicines) {
      _medicineById[medicine.id] = medicine;
      final barcode = medicine.barcode?.trim();
      final ref = _MedRef(
        label: medicine.name,
        existingId: medicine.id,
        barcode: (barcode == null || barcode.isEmpty) ? null : barcode,
        strength: medicine.strength,
        dosageForm: medicine.dosageForm,
      );
      _register(ref, active: medicine.isActive);
    }
  }

  void _register(_MedRef ref, {required bool active}) {
    if (ref.barcode != null) {
      _barcodeRefs.putIfAbsent(ref.barcode!, () => ref);
    }
    _compositeRefs.putIfAbsent(
      _compositeKey(ref.label, ref.strength, ref.dosageForm),
      () => ref,
    );
    (_nameRefs[_normalize(ref.label)] ??= []).add(ref);
    if (active) {
      if (ref.barcode != null) {
        (_activeBarcodeRefs[ref.barcode!] ??= []).add(ref);
      }
      (_activeNameRefs[_normalize(ref.label)] ??= []).add(ref);
    }
  }

  /// The category entries actually referenced by ready medicine rows,
  /// in first-reference order.
  List<BulkCategoryPlanEntry> referencedCategories() => [
    for (final norm in _referencedCategoryOrder) ?_categoryEntries[norm],
  ];

  BulkCategoryPlanEntry _categoryEntryFor(String displayName, String norm) {
    return _categoryEntries.putIfAbsent(
      norm,
      () => BulkCategoryPlanEntry(
        displayName: displayName,
        normalizedName: norm,
      ),
    );
  }

  void _referenceCategory(String norm) {
    if (!_referencedCategoryOrder.contains(norm)) {
      _referencedCategoryOrder.add(norm);
    }
  }

  // -------------------------------------------------------------------
  // Category rows
  // -------------------------------------------------------------------

  List<BulkCategoryRowPlan> planCategoryRows(List<BulkCategoryRow> rows) {
    final plans = <BulkCategoryRowPlan>[];
    final seenSessionNorms = <String>{};
    for (var i = 0; i < rows.length; i++) {
      final name = rows[i].name.trim();
      if (name.isEmpty) {
        plans.add(
          BulkCategoryRowPlan(
            rowIndex: i,
            displayName: name,
            status: BulkCategoryRowStatus.invalid,
            issues: [BulkIssue('fieldMissing', rowIndex: i, field: 'name')],
            normalizedName: null,
            existingId: null,
          ),
        );
        continue;
      }
      final norm = _normalize(name);
      if (!seenSessionNorms.add(norm)) {
        plans.add(
          BulkCategoryRowPlan(
            rowIndex: i,
            displayName: name,
            status: BulkCategoryRowStatus.duplicateInSession,
            issues: [
              BulkIssue('categoryDuplicate', rowIndex: i, field: 'name'),
            ],
            normalizedName: norm,
            existingId: null,
          ),
        );
        continue;
      }
      final entry = _categoryEntryFor(name, norm);
      if (entry.isExisting) {
        plans.add(
          BulkCategoryRowPlan(
            rowIndex: i,
            displayName: name,
            status: BulkCategoryRowStatus.matchedExisting,
            issues: const [],
            normalizedName: norm,
            existingId: entry.existingId,
          ),
        );
      } else {
        plans.add(
          BulkCategoryRowPlan(
            rowIndex: i,
            displayName: name,
            status: BulkCategoryRowStatus.toCreate,
            issues: const [],
            normalizedName: norm,
            existingId: null,
          ),
        );
      }
    }
    return plans;
  }

  // -------------------------------------------------------------------
  // Medicine rows
  // -------------------------------------------------------------------

  List<BulkMedicineRowPlan> planMedicines(
    List<BulkMedicineRow> rows,
    List<BulkCategoryRowPlan> categoryRowPlans,
  ) => [
    for (var i = 0; i < rows.length; i++)
      _planMedicineRow(i, rows[i], categoryRowPlans),
  ];

  /// Resolves a medicine row's category reference to a normalized
  /// category name, adding an issue and returning null on failure.
  String? _resolveCategoryNorm(
    BulkCategoryRef? ref,
    List<BulkCategoryRowPlan> categoryRowPlans,
    List<BulkIssue> issues,
    int rowIndex,
  ) {
    BulkIssue issue(String code) =>
        BulkIssue(code, rowIndex: rowIndex, field: 'category');
    if (ref == null) {
      issues.add(issue('fieldMissing'));
      return null;
    }
    if (ref is ExistingCategoryRef) {
      final category = _categoryById[ref.categoryId];
      if (category == null) {
        issues.add(issue('categoryNotFound'));
        return null;
      }
      if (!category.isActive) {
        issues.add(issue('categoryInactive'));
        return null;
      }
      final norm = _normalize(category.name);
      _categoryEntryFor(category.name, norm);
      return norm;
    }
    if (ref is SessionCategoryRef) {
      if (ref.rowIndex < 0 || ref.rowIndex >= categoryRowPlans.length) {
        issues.add(issue('sessionCategoryInvalid'));
        return null;
      }
      final target = categoryRowPlans[ref.rowIndex];
      if (target.normalizedName == null) {
        issues.add(issue('sessionCategoryInvalid'));
        return null;
      }
      // A duplicate-in-session row resolves through its normalized
      // name to the canonical (first) session row / existing entry.
      _categoryEntryFor(target.displayName, target.normalizedName!);
      return target.normalizedName;
    }
    issues.add(issue('fieldMissing'));
    return null;
  }

  BulkMedicineRowPlan _planMedicineRow(
    int index,
    BulkMedicineRow row,
    List<BulkCategoryRowPlan> categoryRowPlans,
  ) {
    BulkIssue issue(String code, {String? field, String? detail}) =>
        BulkIssue(code, rowIndex: index, field: field, detail: detail);
    final issues = <BulkIssue>[];

    final name = _blankToNull(row.name);
    if (name == null) {
      issues.add(issue('nameMissing', field: 'name'));
    }
    final dosageForm = _blankToNull(row.dosageForm);
    if (dosageForm == null) {
      issues.add(issue('fieldMissing', field: 'dosageForm'));
    }
    final baseUnit = _blankToNull(row.baseUnit);
    if (baseUnit == null) {
      issues.add(issue('fieldMissing', field: 'baseUnit'));
    }
    final categoryNorm = _resolveCategoryNorm(
      row.category,
      categoryRowPlans,
      issues,
      index,
    );

    var reorderLevel = 0.0;
    final reorderResult = _numericText(row.reorderLevel);
    if (reorderResult.code != null) {
      issues.add(issue(reorderResult.code!, field: 'reorderLevel'));
    } else if (reorderResult.value != null) {
      final code = _quantityIssue(reorderResult.value!);
      if (code != null) {
        issues.add(issue(code, field: 'reorderLevel'));
      } else {
        reorderLevel = reorderResult.value!;
      }
    }

    BulkMedicineRowPlan finish(
      BulkRowStatus status,
      BulkMedicineData? data,
    ) => BulkMedicineRowPlan(
      rowIndex: index,
      displayName: name ?? '',
      status: status,
      issues: issues,
      data: data,
    );

    if (issues.isNotEmpty) return finish(BulkRowStatus.invalid, null);

    final data = BulkMedicineData(
      name: name!,
      genericName: _blankToNull(row.genericName),
      brandName: _blankToNull(row.brandName),
      manufacturer: _blankToNull(row.manufacturer),
      strength: _blankToNull(row.strength),
      dosageForm: dosageForm!,
      baseUnit: baseUnit!,
      categoryNormalizedName: categoryNorm!,
      prescriptionStatus: row.prescriptionStatus,
      reorderLevel: reorderLevel,
      barcode: _blankToNull(row.barcode),
      notes: _blankToNull(row.notes),
    );

    final duplicate = _classifyDuplicate(data);
    if (duplicate != null) {
      issues.add(issue(duplicate.code, detail: duplicate.detail));
      final plan = finish(duplicate.status, data);
      if (duplicate.status == BulkRowStatus.duplicate) {
        plan.duplicateOfExistingId = duplicate.matchedRef.existingId;
        plan.duplicateOfSessionRow = duplicate.matchedRef.planRowIndex;
      }
      return plan;
    }

    _register(
      _MedRef(
        label: data.name,
        planRowIndex: index,
        barcode: data.barcode,
        strength: data.strength,
        dosageForm: data.dosageForm,
      ),
      active: true,
    );
    _referenceCategory(categoryNorm);
    return finish(BulkRowStatus.ready, data);
  }

  /// The design §4.3 classification (carried over from the import
  /// planner): exact duplicate when the barcode and the composite
  /// agree on one medicine, or the composite alone matches; potential
  /// duplicate when exactly one signal matches, or only the name
  /// matches.
  ({BulkRowStatus status, String code, String detail, _MedRef matchedRef})?
  _classifyDuplicate(BulkMedicineData data) {
    final barcode = data.barcode?.trim();
    final bRef = (barcode != null && barcode.isNotEmpty)
        ? _barcodeRefs[barcode]
        : null;
    final cRef =
        _compositeRefs[_compositeKey(data.name, data.strength, data.dosageForm)];
    if (bRef != null && cRef != null) {
      final same =
          (bRef.existingId != null && bRef.existingId == cRef.existingId) ||
          (bRef.planRowIndex != null &&
              bRef.planRowIndex == cRef.planRowIndex);
      return same
          ? (
              status: BulkRowStatus.duplicate,
              code: 'duplicateMedicine',
              detail: bRef.label,
              matchedRef: bRef,
            )
          : (
              status: BulkRowStatus.potentialDuplicate,
              code: 'potentialDuplicate',
              detail: bRef.label,
              matchedRef: bRef,
            );
    }
    if (bRef != null) {
      return (
        status: BulkRowStatus.potentialDuplicate,
        code: 'potentialDuplicate',
        detail: bRef.label,
        matchedRef: bRef,
      );
    }
    if (cRef != null) {
      return (
        status: BulkRowStatus.duplicate,
        code: 'duplicateMedicine',
        detail: cRef.label,
        matchedRef: cRef,
      );
    }
    final nameMatches = _nameRefs[_normalize(data.name)];
    if (nameMatches != null && nameMatches.isNotEmpty) {
      return (
        status: BulkRowStatus.potentialDuplicate,
        code: 'potentialDuplicate',
        detail: nameMatches.first.label,
        matchedRef: nameMatches.first,
      );
    }
    return null;
  }

  // -------------------------------------------------------------------
  // Batch rows
  // -------------------------------------------------------------------

  Future<List<BulkBatchRowPlan>> planBatches(
    List<BulkBatchRow> rows,
    List<BulkMedicineRowPlan> medicinePlans,
    Future<List<Batche>> Function(String pharmacyId, String medicineId)
    loadBatches,
  ) async {
    final plans = <BulkBatchRowPlan>[];
    final batchCache = <String, List<Batche>>{};
    final seenInSession = <String, String>{};
    for (var i = 0; i < rows.length; i++) {
      plans.add(
        await _planBatchRow(
          i,
          rows[i],
          medicinePlans,
          loadBatches,
          batchCache,
          seenInSession,
        ),
      );
    }
    return plans;
  }

  /// Resolves a batch row's medicine reference, adding an issue and
  /// returning null on failure. Conservative: a session medicine row
  /// that is not itself committable never silently gains stock.
  _MedRef? _resolveBatchMedicine(
    BulkBatchRow row,
    List<BulkMedicineRowPlan> medicinePlans,
    List<BulkIssue> issues,
    int rowIndex,
  ) {
    final ref = row.medicine;
    if (ref == null) {
      issues.add(
        BulkIssue('fieldMissing', rowIndex: rowIndex, field: 'medicine'),
      );
      return null;
    }
    if (ref is ExistingMedicineRef) {
      final medicine = _medicineById[ref.medicineId];
      if (medicine == null || !medicine.isActive) {
        issues.add(
          BulkIssue('medicineNotFound', rowIndex: rowIndex, field: 'medicine'),
        );
        return null;
      }
      return _MedRef(
        label: medicine.name,
        existingId: medicine.id,
        strength: medicine.strength,
        dosageForm: medicine.dosageForm,
      );
    }
    if (ref is SessionMedicineRef) {
      BulkIssue invalid() => BulkIssue(
        'sessionMedicineInvalid',
        rowIndex: rowIndex,
        field: 'medicine',
      );
      if (ref.rowIndex < 0 || ref.rowIndex >= medicinePlans.length) {
        issues.add(invalid());
        return null;
      }
      final target = medicinePlans[ref.rowIndex];
      if (target.status == BulkRowStatus.ready) {
        return _MedRef(
          label: target.displayName,
          planRowIndex: ref.rowIndex,
          strength: target.data!.strength,
          dosageForm: target.data!.dosageForm,
        );
      }
      if (target.status == BulkRowStatus.duplicate) {
        if (target.duplicateOfExistingId != null) {
          final medicine = _medicineById[target.duplicateOfExistingId!];
          if (medicine != null) {
            return _MedRef(
              label: medicine.name,
              existingId: medicine.id,
              strength: medicine.strength,
              dosageForm: medicine.dosageForm,
            );
          }
        }
        final canonical = target.duplicateOfSessionRow;
        if (canonical != null &&
            canonical >= 0 &&
            canonical < medicinePlans.length &&
            medicinePlans[canonical].status == BulkRowStatus.ready) {
          return _MedRef(
            label: medicinePlans[canonical].displayName,
            planRowIndex: canonical,
            strength: medicinePlans[canonical].data!.strength,
            dosageForm: medicinePlans[canonical].data!.dosageForm,
          );
        }
      }
      issues.add(invalid());
      return null;
    }
    if (ref is IdentifierMedicineRef) {
      return _resolveByIdentifier(
        ref.identifier,
        _blankToNull(row.strength),
        _blankToNull(row.dosageForm),
        issues,
        rowIndex,
      );
    }
    issues.add(
      BulkIssue('fieldMissing', rowIndex: rowIndex, field: 'medicine'),
    );
    return null;
  }

  Future<BulkBatchRowPlan> _planBatchRow(
    int index,
    BulkBatchRow row,
    List<BulkMedicineRowPlan> medicinePlans,
    Future<List<Batche>> Function(String pharmacyId, String medicineId)
    loadBatches,
    Map<String, List<Batche>> batchCache,
    Map<String, String> seenInSession,
  ) async {
    BulkIssue issue(String code, {String? field, String? detail}) =>
        BulkIssue(code, rowIndex: index, field: field, detail: detail);
    final issues = <BulkIssue>[];

    final batchNumber = _blankToNull(row.batchNumber);
    if (batchNumber == null) {
      issues.add(issue('fieldMissing', field: 'batchNumber'));
    }

    double? quantity;
    final quantityResult = _numericText(row.quantity);
    if (quantityResult.code != null) {
      issues.add(issue(quantityResult.code!, field: 'quantity'));
    } else if (quantityResult.value == null) {
      issues.add(issue('fieldMissing', field: 'quantity'));
    } else if (quantityResult.value! <= 0) {
      issues.add(issue('valueNotPositive', field: 'quantity'));
    } else {
      final code = _quantityIssue(quantityResult.value!);
      if (code != null) {
        issues.add(issue(code, field: 'quantity'));
      } else {
        quantity = quantityResult.value;
      }
    }

    // The user enters the TOTAL purchase cost of the batch
    // (C-4.11); the per-unit cost is derived below, once the
    // quantity is known valid — with an invalid quantity no unit
    // cost is computed at all (never a division by zero, never an
    // invented cost).
    double? totalPurchaseCost;
    final totalResult = _numericText(row.totalPurchaseCost);
    if (totalResult.code != null) {
      issues.add(issue(totalResult.code!, field: 'totalPurchaseCost'));
    } else if (totalResult.value == null) {
      issues.add(issue('fieldMissing', field: 'totalPurchaseCost'));
    } else {
      final code = _moneyIssue(totalResult.value!);
      if (code != null) {
        issues.add(issue(code, field: 'totalPurchaseCost'));
      } else {
        totalPurchaseCost = totalResult.value;
      }
    }

    final expiryDate = row.expiryDate.trim();
    if (expiryDate.isEmpty) {
      issues.add(issue('fieldMissing', field: 'expiryDate'));
    } else if (!_isStrictExpiryDate(expiryDate)) {
      issues.add(issue('dateInvalid', field: 'expiryDate'));
    }

    BulkBatchRowPlan finish(BulkRowStatus status, BulkBatchData? data) {
      return BulkBatchRowPlan(
        rowIndex: index,
        displayName: batchNumber ?? '',
        status: status,
        issues: issues,
        data: data,
      );
    }

    if (issues.isNotEmpty) return finish(BulkRowStatus.invalid, null);

    final ref = _resolveBatchMedicine(row, medicinePlans, issues, index);
    if (ref == null) return finish(BulkRowStatus.invalid, null);

    // Both values are proven non-null here: a null would have
    // added an issue above and returned already.
    final totalValue = totalPurchaseCost!;
    final data = BulkBatchData(
      existingMedicineId: ref.existingId,
      sessionMedicineRow: ref.planRowIndex,
      medicineLabel: ref.label,
      batchNumber: batchNumber!,
      quantity: quantity!,
      totalPurchaseCost: totalValue,
      unitPurchasePriceStorage: unitPurchasePriceStorageFromTotal(
        totalCostStorage: ScaledValueConverter.moneyToStorageExact(totalValue),
        quantityStorage: ScaledValueConverter.quantityToStorageExact(quantity),
      ),
      expiryDate: expiryDate,
    );

    // Batch identity: (medicine, batchNumber). Same identity + same
    // expiry → duplicate; same identity + different expiry → conflict
    // (creating it would corrupt FEFO meaning — the receiveGoods
    // rule).
    final medKey = ref.existingId != null
        ? 'db:${ref.existingId}'
        : 'plan:${ref.planRowIndex}';
    final identityKey = '$medKey|${data.batchNumber}';
    String? clashExpiry;
    if (ref.existingId != null) {
      final batches =
          batchCache[ref.existingId!] ??= await loadBatches(
            pharmacyId,
            ref.existingId!,
          );
      for (final batch in batches) {
        if (batch.batchNumber.trim() == data.batchNumber) {
          clashExpiry = batch.expiryDate;
          break;
        }
      }
    }
    clashExpiry ??= seenInSession[identityKey];
    if (clashExpiry != null) {
      final sameExpiry = clashExpiry == data.expiryDate;
      issues.add(
        issue(
          sameExpiry ? 'duplicateBatch' : 'batchExpiryConflict',
          field: 'batchNumber',
        ),
      );
      return finish(
        sameExpiry ? BulkRowStatus.duplicate : BulkRowStatus.invalid,
        data,
      );
    }
    seenInSession[identityKey] = data.expiryDate;
    return finish(BulkRowStatus.ready, data);
  }

  // -------------------------------------------------------------------
  // Price previews (Automatic Selling Price)
  // -------------------------------------------------------------------

  /// Builds the price preview for every medicine the plan touches:
  /// each READY session medicine row (in row order), then each
  /// existing medicine referenced by a ready batch row (in
  /// first-reference order). Session batch contributions use the
  /// validated row values converted exactly to storage.
  Future<List<BulkPricePreview>> planPricePreviews(
    List<BulkMedicineRowPlan> medicinePlans,
    List<BulkBatchRowPlan> batchPlans,
    Future<List<Batche>> Function(String pharmacyId, String medicineId)
    loadBatches,
    int markupPercentX100,
  ) async {
    ({int purchasePrice, int currentQuantity}) sessionContribution(
      BulkBatchData data,
    ) => (
      // The pricing engine consumes per-UNIT costs: the value
      // derived from the entered total (C-4.11), so a batch entered
      // by total prices exactly like the equivalent unit cost.
      purchasePrice: data.unitPurchasePriceStorage,
      currentQuantity: ScaledValueConverter.quantityToStorage(data.quantity),
    );

    final previews = <BulkPricePreview>[];

    for (final row in medicinePlans) {
      if (row.status != BulkRowStatus.ready) continue;
      final contributions = [
        for (final batch in batchPlans)
          if (batch.status == BulkRowStatus.ready &&
              batch.data!.sessionMedicineRow == row.rowIndex)
            sessionContribution(batch.data!),
      ];
      previews.add(
        BulkPricePreview(
          medicineName: row.displayName,
          sessionMedicineRow: row.rowIndex,
          existingMedicineId: null,
          isOverride: false,
          computation: PricingService.computePrice(
            contributions,
            markupPercentX100,
          ),
        ),
      );
    }

    final referencedExisting = <String>[];
    for (final batch in batchPlans) {
      final id = batch.status == BulkRowStatus.ready
          ? batch.data!.existingMedicineId
          : null;
      if (id != null && !referencedExisting.contains(id)) {
        referencedExisting.add(id);
      }
    }
    for (final medicineId in referencedExisting) {
      final medicine = _medicineById[medicineId];
      if (medicine == null) continue;
      if (medicine.sellingPriceIsOverride) {
        previews.add(
          BulkPricePreview(
            medicineName: medicine.name,
            sessionMedicineRow: null,
            existingMedicineId: medicineId,
            isOverride: true,
            computation: null,
          ),
        );
        continue;
      }
      final existing = await loadBatches(pharmacyId, medicineId);
      final contributions = <({int purchasePrice, int currentQuantity})>[
        for (final batch in existing)
          (
            purchasePrice: batch.purchasePrice,
            currentQuantity: batch.currentQuantity,
          ),
        for (final batch in batchPlans)
          if (batch.status == BulkRowStatus.ready &&
              batch.data!.existingMedicineId == medicineId)
            sessionContribution(batch.data!),
      ];
      previews.add(
        BulkPricePreview(
          medicineName: medicine.name,
          sessionMedicineRow: null,
          existingMedicineId: medicineId,
          isOverride: false,
          computation: PricingService.computePrice(
            contributions,
            markupPercentX100,
          ),
        ),
      );
    }
    return previews;
  }

  /// Identifier resolution (the import rule): exact barcode first,
  /// then normalized name; ambiguity is narrowed by the row's
  /// strength/dosageForm disambiguators, never guessed.
  _MedRef? _resolveByIdentifier(
    String identifier,
    String? strength,
    String? dosageForm,
    List<BulkIssue> issues,
    int rowIndex,
  ) {
    var candidates = _activeBarcodeRefs[identifier.trim()] ?? const <_MedRef>[];
    if (candidates.isEmpty) {
      candidates = _activeNameRefs[_normalize(identifier)] ?? const <_MedRef>[];
    }
    if (candidates.isEmpty) {
      issues.add(
        BulkIssue('medicineNotFound', rowIndex: rowIndex, field: 'medicine'),
      );
      return null;
    }
    if (candidates.length == 1) return candidates.single;
    final filtered = candidates.where((ref) {
      if (strength != null &&
          _normalize(ref.strength ?? '') != _normalize(strength)) {
        return false;
      }
      if (dosageForm != null &&
          _normalize(ref.dosageForm) != _normalize(dosageForm)) {
        return false;
      }
      return true;
    }).toList();
    if (filtered.length == 1) return filtered.single;
    issues.add(
      BulkIssue('medicineAmbiguous', rowIndex: rowIndex, field: 'medicine'),
    );
    return null;
  }
}
