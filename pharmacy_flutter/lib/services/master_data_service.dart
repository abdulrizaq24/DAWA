import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/scaled_values.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/daos/category_dao.dart';
import '../data/daos/medicine_dao.dart';
import '../data/daos/supplier_dao.dart';
import '../data/database/database.dart';
import '../domain/enums/app_enums.dart';
import 'authorization_service.dart';

/// Editable medicine fields, in DOMAIN units.
///
/// [sellingPrice] is a plain money amount (e.g. 15000.0) and
/// [reorderLevel] a plain quantity; the service converts them to the V2
/// scaled-integer storage representation (×100 / ×1000) after validation.
///
/// The medicines table has NO purchase-price column and NO supplier link:
/// purchase prices live on batch/receipt rows (historical records), so
/// medicine price editing covers the selling price only, and supplier
/// data is managed through the supplier operations below.
class MedicineInput {
  final String name;
  final String? genericName;
  final String? brandName;
  final String? manufacturer;
  final String dosageForm;
  final String? strength;
  final String baseUnit;
  final String categoryId;
  final ControlledStatus prescriptionStatus;
  final double sellingPrice;
  final double reorderLevel;
  final String? barcode;
  final String? notes;

  const MedicineInput({
    required this.name,
    this.genericName,
    this.brandName,
    this.manufacturer,
    required this.dosageForm,
    this.strength,
    required this.baseUnit,
    required this.categoryId,
    required this.prescriptionStatus,
    required this.sellingPrice,
    required this.reorderLevel,
    this.barcode,
    this.notes,
  });
}

/// Editable category fields.
class CategoryInput {
  final String name;
  final String? description;

  const CategoryInput({required this.name, this.description});
}

/// Editable supplier fields.
class SupplierInput {
  final String name;
  final String? contactPerson;
  final String? phone;
  final String? email;
  final String? address;
  final String? notes;

  const SupplierInput({
    required this.name,
    this.contactPerson,
    this.phone,
    this.email,
    this.address,
    this.notes,
  });
}

/// Master-data management for medicines, categories, and suppliers
/// (Completion Phase D).
///
/// Every mutation resolves its actor through [AuthorizationService] and
/// requires [Permission.manageMasterData] — granted to BOTH Admin and
/// Pharmacist by the Phase D policy — so the rules hold even if a caller
/// bypasses the UI. Mutations and their audit rows are written in ONE
/// database transaction: a failed operation leaves neither a partial
/// mutation nor a misleading success audit record.
///
/// There is deliberately NO delete operation: master data referenced by
/// historical transactions is deactivated, never hard-deleted, and batch,
/// sale, and purchase history is never rewritten here.
class MasterDataService {
  final AppDatabase _db;
  final IMedicineDao _medicineDao;
  final ICategoryDao _categoryDao;
  final ISupplierDao _supplierDao;
  final IAuditDao _auditDao;
  final AuthorizationService _authz;

  MasterDataService(
    this._db,
    IAuthDao authDao,
    this._medicineDao,
    this._categoryDao,
    this._supplierDao,
    this._auditDao,
  ) : _authz = AuthorizationService(authDao);

  // ---------------------------------------------------------------------
  // Medicines
  // ---------------------------------------------------------------------

  /// Creates a medicine with the entered selling price as its
  /// PROVISIONAL price (Automatic Selling Price): the row is created
  /// with the override flag OFF, so the price is a starting value,
  /// not a protected manual price — creating an override is the
  /// Admin-only [PricingService.overridePrice] action, and
  /// manageMasterData is a both-roles permission. With zero stock
  /// the entered price stands (recalculation never fires without a
  /// cost basis); the first stock-changing event prices the medicine
  /// from its actual remaining stock.
  Future<Medicine> createMedicine(String actorId, MedicineInput input) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageMasterData,
    );
    final pharmacyId = actor.user.pharmacyId;
    final valid = _validateMedicineInput(input);
    await _requireUsableCategory(pharmacyId, valid.categoryId);

    final newId = UuidGenerator.v4();
    final ts = nowMs();

    return _db.transaction(() async {
      final created = await _medicineDao.insert(
        MedicinesCompanion(
          id: Value(newId),
          pharmacyId: Value(pharmacyId),
          categoryId: Value(valid.categoryId),
          name: Value(valid.name),
          genericName: Value(valid.genericName),
          brandName: Value(valid.brandName),
          manufacturer: Value(valid.manufacturer),
          dosageForm: Value(valid.dosageForm),
          strength: Value(valid.strength),
          baseUnit: Value(valid.baseUnit),
          prescriptionStatus: Value(valid.prescriptionStatus),
          sellingPrice: Value(valid.sellingPriceStorage),
          sellingPriceIsOverride: const Value(false),
          reorderLevel: Value(valid.reorderLevelStorage),
          barcode: Value(valid.barcode),
          isActive: const Value(true),
          notes: Value(valid.notes),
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
          'name': valid.name,
          'categoryId': valid.categoryId,
          'prescriptionStatus': valid.prescriptionStatus.name,
          'sellingPrice': valid.sellingPrice,
          'reorderLevel': valid.reorderLevel,
          'isActive': true,
        },
      );
      return created;
    });
  }

  /// Updates a medicine's catalogue fields. The selling price is
  /// deliberately NOT among them (Automatic Selling Price, brief §8):
  /// [MedicineInput.sellingPrice] is still validated (a negative or
  /// over-precise value is rejected as before), but the stored price
  /// and the override flag are carried over unchanged — prices change
  /// only through automatic recalculation or the Admin-only
  /// [PricingService.overridePrice] action. The audit payload
  /// therefore records the STORED price on both sides.
  Future<Medicine> updateMedicine(
    String actorId,
    String medicineId,
    MedicineInput input,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageMasterData,
    );
    final pharmacyId = actor.user.pharmacyId;
    final existing = await _loadMedicine(pharmacyId, medicineId);
    final valid = _validateMedicineInput(input);
    await _requireUsableCategory(pharmacyId, valid.categoryId);

    await _db.transaction(() async {
      // Full-row companion (built from the stored row) because the DAO's
      // update uses replace semantics: id, pharmacyId, createdAt, and
      // isActive are carried over unchanged — and so are sellingPrice
      // and sellingPriceIsOverride (see the method doc: catalogue
      // edits never move a price).
      final updated = existing.toCompanion(false).copyWith(
        categoryId: Value(valid.categoryId),
        name: Value(valid.name),
        genericName: Value(valid.genericName),
        brandName: Value(valid.brandName),
        manufacturer: Value(valid.manufacturer),
        dosageForm: Value(valid.dosageForm),
        strength: Value(valid.strength),
        baseUnit: Value(valid.baseUnit),
        prescriptionStatus: Value(valid.prescriptionStatus),
        reorderLevel: Value(valid.reorderLevelStorage),
        barcode: Value(valid.barcode),
        notes: Value(valid.notes),
        updatedAt: Value(nowMs()),
      );
      await _medicineDao.updateMedicine(updated);
      await _writeAudit(
        actorId: actorId,
        pharmacyId: pharmacyId,
        action: 'medicine.updated',
        entityType: 'medicine',
        entityId: medicineId,
        oldValues: {
          'name': existing.name,
          'categoryId': existing.categoryId,
          'prescriptionStatus': existing.prescriptionStatus.name,
          'sellingPrice': ScaledValueConverter.storageToMoney(
            existing.sellingPrice,
          ),
          'reorderLevel': ScaledValueConverter.storageToQuantity(
            existing.reorderLevel,
          ),
        },
        newValues: {
          'name': valid.name,
          'categoryId': valid.categoryId,
          'prescriptionStatus': valid.prescriptionStatus.name,
          // The stored price, unchanged by this edit (see method doc).
          'sellingPrice': ScaledValueConverter.storageToMoney(
            existing.sellingPrice,
          ),
          'reorderLevel': valid.reorderLevel,
        },
      );
    });

    return (await _medicineDao.getById(medicineId))!.medicine;
  }

  Future<Medicine> setMedicineActive(
    String actorId,
    String medicineId,
    bool active,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageMasterData,
    );
    final pharmacyId = actor.user.pharmacyId;
    final existing = await _loadMedicine(pharmacyId, medicineId);

    if (existing.isActive == active) return existing;

    await _db.transaction(() async {
      await _medicineDao.toggleActive(medicineId, active);
      await _writeAudit(
        actorId: actorId,
        pharmacyId: pharmacyId,
        action: active ? 'medicine.activated' : 'medicine.deactivated',
        entityType: 'medicine',
        entityId: medicineId,
        oldValues: {'isActive': existing.isActive},
        newValues: {'isActive': active},
      );
    });

    return (await _medicineDao.getById(medicineId))!.medicine;
  }

  // ---------------------------------------------------------------------
  // Categories
  // ---------------------------------------------------------------------

  Future<Category> createCategory(String actorId, CategoryInput input) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageMasterData,
    );
    final pharmacyId = actor.user.pharmacyId;
    final name = _validateEntityName(input.name, 'Category');
    await _requireUniqueCategoryName(pharmacyId, name);

    final newId = UuidGenerator.v4();
    final ts = nowMs();

    return _db.transaction(() async {
      final created = await _categoryDao.insert(
        CategoriesCompanion(
          id: Value(newId),
          pharmacyId: Value(pharmacyId),
          name: Value(name),
          description: Value(_blankToNull(input.description)),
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
        newValues: {'name': name, 'isActive': true},
      );
      return created;
    });
  }

  Future<Category> updateCategory(
    String actorId,
    String categoryId,
    CategoryInput input,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageMasterData,
    );
    final pharmacyId = actor.user.pharmacyId;
    final existing = await _loadCategory(pharmacyId, categoryId);
    final name = _validateEntityName(input.name, 'Category');
    await _requireUniqueCategoryName(pharmacyId, name, excludingId: categoryId);

    await _db.transaction(() async {
      final updated = existing.toCompanion(false).copyWith(
        name: Value(name),
        description: Value(_blankToNull(input.description)),
        updatedAt: Value(nowMs()),
      );
      await _categoryDao.updateCategory(updated);
      await _writeAudit(
        actorId: actorId,
        pharmacyId: pharmacyId,
        action: 'category.updated',
        entityType: 'category',
        entityId: categoryId,
        oldValues: {'name': existing.name},
        newValues: {'name': name},
      );
    });

    return (await _categoryDao.getById(categoryId))!;
  }

  Future<Category> setCategoryActive(
    String actorId,
    String categoryId,
    bool active,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageMasterData,
    );
    final pharmacyId = actor.user.pharmacyId;
    final existing = await _loadCategory(pharmacyId, categoryId);

    if (existing.isActive == active) return existing;

    await _db.transaction(() async {
      await _categoryDao.toggleActive(categoryId, active);
      await _writeAudit(
        actorId: actorId,
        pharmacyId: pharmacyId,
        action: active ? 'category.activated' : 'category.deactivated',
        entityType: 'category',
        entityId: categoryId,
        oldValues: {'isActive': existing.isActive},
        newValues: {'isActive': active},
      );
    });

    return (await _categoryDao.getById(categoryId))!;
  }

  // ---------------------------------------------------------------------
  // Suppliers
  // ---------------------------------------------------------------------

  Future<Supplier> createSupplier(String actorId, SupplierInput input) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageMasterData,
    );
    final pharmacyId = actor.user.pharmacyId;
    final valid = _validateSupplierInput(input);
    await _requireUniqueSupplierName(pharmacyId, valid.name);

    final newId = UuidGenerator.v4();
    final ts = nowMs();

    return _db.transaction(() async {
      final created = await _supplierDao.insert(
        SuppliersCompanion(
          id: Value(newId),
          pharmacyId: Value(pharmacyId),
          name: Value(valid.name),
          contactPerson: Value(valid.contactPerson),
          phone: Value(valid.phone),
          email: Value(valid.email),
          address: Value(valid.address),
          isActive: const Value(true),
          notes: Value(valid.notes),
          createdAt: Value(ts),
          updatedAt: Value(ts),
        ),
      );
      await _writeAudit(
        actorId: actorId,
        pharmacyId: pharmacyId,
        action: 'supplier.created',
        entityType: 'supplier',
        entityId: newId,
        newValues: {'name': valid.name, 'isActive': true},
      );
      return created;
    });
  }

  Future<Supplier> updateSupplier(
    String actorId,
    String supplierId,
    SupplierInput input,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageMasterData,
    );
    final pharmacyId = actor.user.pharmacyId;
    final existing = await _loadSupplier(pharmacyId, supplierId);
    final valid = _validateSupplierInput(input);
    await _requireUniqueSupplierName(
      pharmacyId,
      valid.name,
      excludingId: supplierId,
    );

    await _db.transaction(() async {
      final updated = existing.toCompanion(false).copyWith(
        name: Value(valid.name),
        contactPerson: Value(valid.contactPerson),
        phone: Value(valid.phone),
        email: Value(valid.email),
        address: Value(valid.address),
        notes: Value(valid.notes),
        updatedAt: Value(nowMs()),
      );
      await _supplierDao.updateSupplier(updated);
      await _writeAudit(
        actorId: actorId,
        pharmacyId: pharmacyId,
        action: 'supplier.updated',
        entityType: 'supplier',
        entityId: supplierId,
        oldValues: {'name': existing.name},
        newValues: {'name': valid.name},
      );
    });

    return (await _supplierDao.getById(supplierId))!;
  }

  Future<Supplier> setSupplierActive(
    String actorId,
    String supplierId,
    bool active,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.manageMasterData,
    );
    final pharmacyId = actor.user.pharmacyId;
    final existing = await _loadSupplier(pharmacyId, supplierId);

    if (existing.isActive == active) return existing;

    await _db.transaction(() async {
      await _supplierDao.toggleActive(supplierId, active);
      await _writeAudit(
        actorId: actorId,
        pharmacyId: pharmacyId,
        action: active ? 'supplier.activated' : 'supplier.deactivated',
        entityType: 'supplier',
        entityId: supplierId,
        oldValues: {'isActive': existing.isActive},
        newValues: {'isActive': active},
      );
    });

    return (await _supplierDao.getById(supplierId))!;
  }

  // ---------------------------------------------------------------------
  // Target loading (pharmacy scoping)
  // ---------------------------------------------------------------------

  /// Loads a medicine and enforces pharmacy scoping: a record outside the
  /// actor's pharmacy is indistinguishable from a missing record.
  Future<Medicine> _loadMedicine(String pharmacyId, String medicineId) async {
    final found = await _medicineDao.getById(medicineId);
    if (found == null || found.medicine.pharmacyId != pharmacyId) {
      throw const NotFoundException('Medicine not found.');
    }
    return found.medicine;
  }

  Future<Category> _loadCategory(String pharmacyId, String categoryId) async {
    final target = await _categoryDao.getById(categoryId);
    if (target == null || target.pharmacyId != pharmacyId) {
      throw const NotFoundException('Category not found.');
    }
    return target;
  }

  Future<Supplier> _loadSupplier(String pharmacyId, String supplierId) async {
    final target = await _supplierDao.getById(supplierId);
    if (target == null || target.pharmacyId != pharmacyId) {
      throw const NotFoundException('Supplier not found.');
    }
    return target;
  }

  /// A category assigned to a medicine must exist, belong to the actor's
  /// pharmacy, and be active. (Medicines created earlier keep referencing
  /// a category that is deactivated later; only new assignments are
  /// restricted to active categories.)
  Future<void> _requireUsableCategory(
    String pharmacyId,
    String categoryId,
  ) async {
    final category = await _categoryDao.getById(categoryId);
    if (category == null || category.pharmacyId != pharmacyId) {
      throw const ValidationException(
        'The selected category does not exist.',
      );
    }
    if (!category.isActive) {
      throw const ValidationException(
        'The selected category is inactive and cannot be assigned.',
      );
    }
  }

  // ---------------------------------------------------------------------
  // Validation
  // ---------------------------------------------------------------------

  _ValidMedicine _validateMedicineInput(MedicineInput input) {
    final name = input.name.trim();
    if (name.isEmpty) {
      throw const ValidationException('Medicine name cannot be empty.');
    }
    final dosageForm = input.dosageForm.trim();
    if (dosageForm.isEmpty) {
      throw const ValidationException('Dosage form cannot be empty.');
    }
    final baseUnit = input.baseUnit.trim();
    if (baseUnit.isEmpty) {
      throw const ValidationException('Base unit cannot be empty.');
    }
    final sellingPriceStorage = _validateMoney(
      input.sellingPrice,
      'Selling price',
    );
    final reorderLevelStorage = _validateQuantity(
      input.reorderLevel,
      'Reorder level',
    );
    return _ValidMedicine(
      name: name,
      genericName: _blankToNull(input.genericName),
      brandName: _blankToNull(input.brandName),
      manufacturer: _blankToNull(input.manufacturer),
      dosageForm: dosageForm,
      strength: _blankToNull(input.strength),
      baseUnit: baseUnit,
      categoryId: input.categoryId,
      prescriptionStatus: input.prescriptionStatus,
      sellingPrice: input.sellingPrice,
      sellingPriceStorage: sellingPriceStorage,
      reorderLevel: input.reorderLevel,
      reorderLevelStorage: reorderLevelStorage,
      barcode: _blankToNull(input.barcode),
      notes: _blankToNull(input.notes),
    );
  }

  /// Money must be finite, non-negative, and exactly representable in the
  /// V2 storage representation (minor units, ×100). Values that would
  /// require rounding are rejected instead of being silently adjusted.
  int _validateMoney(double value, String field) {
    if (!value.isFinite) {
      throw ValidationException('$field must be a valid number.');
    }
    if (value < 0) {
      throw ValidationException('$field cannot be negative.');
    }
    try {
      return ScaledValueConverter.moneyToStorageExact(value);
    } on ExactPrecisionException {
      throw ValidationException(
        '$field has more decimal places than the storage format supports.',
      );
    } on RangeError {
      throw ValidationException('$field is too large.');
    }
  }

  /// Quantities follow the same rule at the ×1000 storage scale.
  int _validateQuantity(double value, String field) {
    if (!value.isFinite) {
      throw ValidationException('$field must be a valid number.');
    }
    if (value < 0) {
      throw ValidationException('$field cannot be negative.');
    }
    try {
      return ScaledValueConverter.quantityToStorageExact(value);
    } on ExactPrecisionException {
      throw ValidationException(
        '$field has more decimal places than the storage format supports.',
      );
    } on RangeError {
      throw ValidationException('$field is too large.');
    }
  }

  String _validateEntityName(String raw, String entity) {
    final clean = raw.trim();
    if (clean.isEmpty) {
      throw ValidationException('$entity name cannot be empty.');
    }
    return clean;
  }

  Future<void> _requireUniqueCategoryName(
    String pharmacyId,
    String name, {
    String? excludingId,
  }) async {
    final all = await _categoryDao.getAll(pharmacyId, activeOnly: false);
    final needle = name.toLowerCase();
    final clash = all.any(
      (c) => c.id != excludingId && c.name.trim().toLowerCase() == needle,
    );
    if (clash) {
      throw const ValidationException(
        'A category with this name already exists.',
      );
    }
  }

  Future<void> _requireUniqueSupplierName(
    String pharmacyId,
    String name, {
    String? excludingId,
  }) async {
    final all = await _supplierDao.getAll(pharmacyId, activeOnly: false);
    final needle = name.toLowerCase();
    final clash = all.any(
      (s) => s.id != excludingId && s.name.trim().toLowerCase() == needle,
    );
    if (clash) {
      throw const ValidationException(
        'A supplier with this name already exists.',
      );
    }
  }

  static final RegExp _emailPattern = RegExp(
    r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
  );
  static final RegExp _phonePattern = RegExp(r'^[0-9+\s\-()]+$');

  _ValidSupplier _validateSupplierInput(SupplierInput input) {
    final name = _validateEntityName(input.name, 'Supplier');
    final email = _blankToNull(input.email);
    if (email != null && !_emailPattern.hasMatch(email)) {
      throw const ValidationException('Supplier email is not valid.');
    }
    final phone = _blankToNull(input.phone);
    if (phone != null &&
        (phone.length < 6 || phone.length > 20 || !_phonePattern.hasMatch(phone))) {
      throw const ValidationException('Supplier phone number is not valid.');
    }
    return _ValidSupplier(
      name: name,
      contactPerson: _blankToNull(input.contactPerson),
      phone: phone,
      email: email,
      address: _blankToNull(input.address),
      notes: _blankToNull(input.notes),
    );
  }

  String? _blankToNull(String? value) {
    final clean = value?.trim();
    return (clean == null || clean.isEmpty) ? null : clean;
  }

  // ---------------------------------------------------------------------
  // Audit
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
}

/// Medicine input after validation and storage conversion.
class _ValidMedicine {
  final String name;
  final String? genericName;
  final String? brandName;
  final String? manufacturer;
  final String dosageForm;
  final String? strength;
  final String baseUnit;
  final String categoryId;
  final ControlledStatus prescriptionStatus;
  final double sellingPrice;
  final int sellingPriceStorage;
  final double reorderLevel;
  final int reorderLevelStorage;
  final String? barcode;
  final String? notes;

  const _ValidMedicine({
    required this.name,
    required this.genericName,
    required this.brandName,
    required this.manufacturer,
    required this.dosageForm,
    required this.strength,
    required this.baseUnit,
    required this.categoryId,
    required this.prescriptionStatus,
    required this.sellingPrice,
    required this.sellingPriceStorage,
    required this.reorderLevel,
    required this.reorderLevelStorage,
    required this.barcode,
    required this.notes,
  });
}

/// Supplier input after validation and normalization.
class _ValidSupplier {
  final String name;
  final String? contactPerson;
  final String? phone;
  final String? email;
  final String? address;
  final String? notes;

  const _ValidSupplier({
    required this.name,
    required this.contactPerson,
    required this.phone,
    required this.email,
    required this.address,
    required this.notes,
  });
}
