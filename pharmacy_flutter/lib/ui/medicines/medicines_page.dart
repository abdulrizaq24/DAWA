import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../../data/daos/inventory_dao.dart';
import '../../data/daos/medicine_dao.dart';
import '../../data/database/database.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/authorization_service.dart';
import '../../services/master_data_service.dart';
import '../../app/theme.dart';
import '../shared/adjust_stock_dialog.dart';
import '../shared/error_messages.dart';
import '../shared/load_error_state.dart';
import '../shared/responsive.dart';
import '../shared/status_badge.dart';

class MedicinesPage extends ConsumerStatefulWidget {
  const MedicinesPage({super.key});

  @override
  ConsumerState<MedicinesPage> createState() => _MedicinesPageState();
}

class _MedicinesPageState extends ConsumerState<MedicinesPage> {
  final _searchController = TextEditingController();
  String? _selectedCategoryId;

  // Phase E4 (finding F-2): the medicines list stream is held in
  // state so the error state's Retry can recreate it. The key tracks
  // exactly the arguments the stream is built from (pharmacy, search
  // text, category filter).
  Stream<List<MedicineWithCategory>>? _listStream;
  String? _listKey;

  Stream<List<MedicineWithCategory>> _listStreamFor(String pharmacyId) {
    final key = '$pharmacyId|${_searchController.text}|$_selectedCategoryId';
    if (_listStream == null || _listKey != key) {
      _listKey = key;
      _listStream = ref
          .read(medicineDaoProvider)
          .watchAll(
            pharmacyId,
            searchQuery: _searchController.text,
            categoryId: _selectedCategoryId,
            activeOnly: false,
          );
    }
    return _listStream!;
  }

  void _reloadList() {
    setState(() {
      _listStream = null;
    });
  }

  // ---------------------------------------------------------------------
  // C-5.3 presentation state: status filter + pagination over the
  // list-stream snapshot, the full-catalog stream behind the KPI
  // counts and per-category counts, the categories stream behind the
  // side panel, and the low-stock KPI future. None of this touches a
  // service, DAO contract, or business rule: the list stream still
  // applies search + category at the DAO exactly as before, and the
  // status filter / paging only slice what the snapshot already
  // delivered.
  // ---------------------------------------------------------------------

  String _statusFilter = 'all';
  int _page = 1;
  int _pageSize = 8;

  Stream<List<MedicineWithCategory>>? _catalogStream;
  String? _catalogKey;

  Stream<List<MedicineWithCategory>> _catalogStreamFor(String pharmacyId) {
    if (_catalogStream == null || _catalogKey != pharmacyId) {
      _catalogKey = pharmacyId;
      _catalogStream = ref
          .read(medicineDaoProvider)
          .watchAll(pharmacyId, activeOnly: false);
    }
    return _catalogStream!;
  }

  Stream<List<Category>>? _categoriesStream;
  String? _categoriesKey;

  Stream<List<Category>> _categoriesStreamFor(String pharmacyId) {
    if (_categoriesStream == null || _categoriesKey != pharmacyId) {
      _categoriesKey = pharmacyId;
      _categoriesStream = ref
          .read(categoryDaoProvider)
          .watchAll(pharmacyId, activeOnly: false);
    }
    return _categoriesStream!;
  }

  // Drift watch streams are single-subscription: a stream instance
  // held in state may feed exactly ONE StreamBuilder. The KPI row
  // and the categories panel therefore hold separate instances of
  // the same queries (the pre-C-5.3 page likewise ran several
  // independent category watch streams at once).
  Stream<List<Category>>? _kpiCategoriesStream;
  String? _kpiCategoriesKey;

  Stream<List<Category>> _kpiCategoriesStreamFor(String pharmacyId) {
    if (_kpiCategoriesStream == null || _kpiCategoriesKey != pharmacyId) {
      _kpiCategoriesKey = pharmacyId;
      _kpiCategoriesStream = ref
          .read(categoryDaoProvider)
          .watchAll(pharmacyId, activeOnly: false);
    }
    return _kpiCategoriesStream!;
  }

  Stream<List<MedicineWithCategory>>? _countsCatalogStream;
  String? _countsCatalogKey;

  Stream<List<MedicineWithCategory>> _countsCatalogStreamFor(
    String pharmacyId,
  ) {
    if (_countsCatalogStream == null || _countsCatalogKey != pharmacyId) {
      _countsCatalogKey = pharmacyId;
      _countsCatalogStream = ref
          .read(medicineDaoProvider)
          .watchAll(pharmacyId, activeOnly: false);
    }
    return _countsCatalogStream!;
  }

  void _reloadCategories() {
    setState(() {
      _categoriesStream = null;
    });
  }

  Future<List<LowStockMedicine>>? _lowStockFuture;
  String? _lowStockPharmacyId;

  Future<List<LowStockMedicine>> _lowStockFutureFor(String pharmacyId) {
    if (_lowStockFuture == null || _lowStockPharmacyId != pharmacyId) {
      _lowStockPharmacyId = pharmacyId;
      _lowStockFuture = ref
          .read(inventoryServiceProvider)
          .getLowStockMedicines(pharmacyId);
    }
    return _lowStockFuture!;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String get _actorId => ref.read(authStateProvider).currentUser?.id ?? '';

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
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(loc.t('cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(loc.t('confirmCancellation')),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  // ---------------------------------------------------------------------
  // Medicine create / edit
  // ---------------------------------------------------------------------

  void _showMedicineFormDialog({
    Medicine? existing,
    required List<Category> categories,
  }) {
    final loc = AppLocalizations.of(context);
    if (categories.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.t('createCategoryFirst')),
          backgroundColor: AppColors.warning,
        ),
      );
      return;
    }

    final formKey = GlobalKey<FormState>();
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final genericCtrl = TextEditingController(
      text: existing?.genericName ?? '',
    );
    final brandCtrl = TextEditingController(text: existing?.brandName ?? '');
    final manufacturerCtrl = TextEditingController(
      text: existing?.manufacturer ?? '',
    );
    final barcodeCtrl = TextEditingController(text: existing?.barcode ?? '');
    final dosageCtrl = TextEditingController(
      text: existing?.dosageForm ?? 'Tablet',
    );
    final strengthCtrl = TextEditingController(text: existing?.strength ?? '');
    final baseUnitCtrl = TextEditingController(
      text: existing?.baseUnit ?? 'Strip',
    );
    final priceCtrl = TextEditingController(
      text: existing == null
          ? ''
          : ScaledValueConverter.storageToMoney(
              existing.sellingPrice,
            ).toString(),
    );
    final reorderCtrl = TextEditingController(
      text: existing == null
          ? '10'
          : ScaledValueConverter.storageToQuantity(
              existing.reorderLevel,
            ).toString(),
    );
    final notesCtrl = TextEditingController(text: existing?.notes ?? '');
    String selectedCatId = existing?.categoryId ?? categories.first.id;
    if (!categories.any((c) => c.id == selectedCatId)) {
      // The medicine's current category may be inactive (not offered for
      // new assignments); preselect the first active category instead.
      selectedCatId = categories.first.id;
    }
    ControlledStatus selectedStatus =
        existing?.prescriptionStatus ?? ControlledStatus.otc;
    final originalStatus = existing?.prescriptionStatus;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final dosageField = TextFormField(
            controller: dosageCtrl,
            decoration: InputDecoration(labelText: '${loc.t('dosageForm')} *'),
            validator: (v) =>
                v == null || v.trim().isEmpty ? loc.t('requiredField') : null,
          );
          final strengthField = TextFormField(
            controller: strengthCtrl,
            decoration: InputDecoration(labelText: loc.t('strength')),
          );
          final baseUnitField = TextFormField(
            controller: baseUnitCtrl,
            decoration: InputDecoration(labelText: '${loc.t('baseUnit')} *'),
            validator: (v) =>
                v == null || v.trim().isEmpty ? loc.t('requiredField') : null,
          );
          return AlertDialog(
            title: Text(
              existing == null ? loc.t('newMedicine') : loc.t('editMedicine'),
            ),
            content: SizedBox(
              width: clampedDialogWidth(ctx, 500),
              child: Form(
                key: formKey,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextFormField(
                        controller: nameCtrl,
                        decoration: InputDecoration(
                          labelText: '${loc.t('medicineName')} *',
                        ),
                        validator: (v) => v == null || v.trim().isEmpty
                            ? loc.t('requiredField')
                            : null,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: genericCtrl,
                              decoration: InputDecoration(
                                labelText: loc.t('genericName'),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextFormField(
                              controller: brandCtrl,
                              decoration: InputDecoration(
                                labelText: loc.t('brandName'),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: manufacturerCtrl,
                              decoration: InputDecoration(
                                labelText: loc.t('manufacturer'),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextFormField(
                              controller: barcodeCtrl,
                              decoration: InputDecoration(
                                labelText: loc.t('barcode'),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: selectedCatId,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: '${loc.t('category')} *',
                        ),
                        items: categories.map((c) {
                          return DropdownMenuItem(
                            value: c.id,
                            child: Text(c.name),
                          );
                        }).toList(),
                        onChanged: (v) {
                          if (v != null) setDlgState(() => selectedCatId = v);
                        },
                      ),
                      const SizedBox(height: 12),
                      if (MediaQuery.sizeOf(ctx).width <
                          AppBreakpoints.mobile) ...[
                        dosageField,
                        const SizedBox(height: 12),
                        strengthField,
                        const SizedBox(height: 12),
                        baseUnitField,
                      ] else
                        Row(
                          children: [
                            Expanded(child: dosageField),
                            const SizedBox(width: 12),
                            Expanded(child: strengthField),
                            const SizedBox(width: 12),
                            Expanded(child: baseUnitField),
                          ],
                        ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: priceCtrl,
                              keyboardType: TextInputType.number,
                              // Automatic Selling Price: on EDIT the
                              // price is read-only for every role —
                              // prices change only through automatic
                              // recalculation or the Admin override
                              // action. On CREATE the entered price is
                              // the medicine's provisional price.
                              readOnly: existing != null,
                              decoration: InputDecoration(
                                labelText: existing == null
                                    ? '${loc.t('sellingPrice')} *'
                                    : loc.t('sellingPrice'),
                              ),
                              validator: (v) {
                                if (existing != null) return null;
                                final parsed = double.tryParse(v ?? '');
                                if (parsed == null) {
                                  return loc.t('requiredField');
                                }
                                if (parsed < 0) return loc.t('validNumber');
                                return null;
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextFormField(
                              controller: reorderCtrl,
                              keyboardType: TextInputType.number,
                              decoration: InputDecoration(
                                labelText: loc.t('reorderLevel'),
                              ),
                              validator: (v) {
                                final parsed = double.tryParse(v ?? '');
                                if (parsed == null || parsed < 0) {
                                  return loc.t('validNumber');
                                }
                                return null;
                              },
                            ),
                          ),
                        ],
                      ),
                      if (existing != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          loc.t('priceManagedAutomatically'),
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      DropdownButtonFormField<ControlledStatus>(
                        initialValue: selectedStatus,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: loc.t('regulation'),
                        ),
                        items: ControlledStatus.values.map((s) {
                          return DropdownMenuItem(
                            value: s,
                            child: Text(loc.t(s.localizationKey)),
                          );
                        }).toList(),
                        onChanged: (v) {
                          if (v != null) setDlgState(() => selectedStatus = v);
                        },
                      ),
                      if ((originalStatus != null &&
                              selectedStatus != originalStatus) ||
                          (originalStatus == null &&
                              selectedStatus != ControlledStatus.otc)) ...[
                        const SizedBox(height: 8),
                        Text(
                          loc.t('classificationChangeWarning'),
                          style: TextStyle(
                            color: AppColors.warningText,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: notesCtrl,
                        maxLines: 2,
                        decoration: InputDecoration(labelText: loc.t('notes')),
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
                onPressed: () async {
                  if (!formKey.currentState!.validate()) return;
                  final input = MedicineInput(
                    name: nameCtrl.text,
                    genericName: genericCtrl.text,
                    brandName: brandCtrl.text,
                    manufacturer: manufacturerCtrl.text,
                    barcode: barcodeCtrl.text,
                    dosageForm: dosageCtrl.text,
                    strength: strengthCtrl.text,
                    baseUnit: baseUnitCtrl.text,
                    categoryId: selectedCatId,
                    prescriptionStatus: selectedStatus,
                    sellingPrice: double.parse(priceCtrl.text.trim()),
                    reorderLevel: double.parse(reorderCtrl.text.trim()),
                    notes: notesCtrl.text,
                  );
                  try {
                    final service = ref.read(masterDataServiceProvider);
                    if (existing == null) {
                      await service.createMedicine(_actorId, input);
                    } else {
                      await service.updateMedicine(
                        _actorId,
                        existing.id,
                        input,
                      );
                    }
                    if (ctx.mounted) Navigator.pop(ctx);
                    _showSuccess(loc.t('medicineSaved'));
                  } catch (e) {
                    _showError(e);
                  }
                },
                child: Text(loc.t('save')),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _toggleMedicineActive(Medicine medicine) async {
    final loc = AppLocalizations.of(context);
    final activating = !medicine.isActive;
    final confirmed = await _confirm(
      activating ? loc.t('activate') : loc.t('deactivate'),
      activating
          ? loc.t('activateMedicineConfirm')
          : loc.t('deactivateMedicineConfirm'),
    );
    if (!confirmed) return;
    try {
      await ref
          .read(masterDataServiceProvider)
          .setMedicineActive(_actorId, medicine.id, activating);
      _showSuccess(
        loc.t(activating ? 'medicineActivated' : 'medicineDeactivated'),
      );
    } catch (e) {
      _showError(e);
    }
  }

  // ---------------------------------------------------------------------
  // C-11: stock management from the medicines list. Every mutation
  // goes through the shared adjust-stock dialog (which calls
  // InventoryService.adjustStock) — this handler only resolves WHICH
  // batch the action applies to: straight through for a single
  // candidate, a picker when the medicine has several. Delete is a
  // write-off to zero of a batch that still holds stock. Add on a
  // medicine with no batches opens the first-batch creation form
  // (InventoryService.createBatch — the standalone counterpart of
  // the receiving/bulk-entry batch creation).
  // ---------------------------------------------------------------------

  Future<void> _onStockAction(Medicine medicine, StockAdjustMode mode) async {
    final loc = AppLocalizations.of(context);
    final pharmacyId = ref.read(authStateProvider).currentPharmacy?.id ?? '';
    final List<Batche> batches;
    try {
      batches = await ref
          .read(batchDaoProvider)
          .getBatchesForMedicine(pharmacyId, medicine.id);
    } catch (e) {
      _showError(e);
      return;
    }
    if (!context.mounted) return;

    if (batches.isEmpty) {
      if (mode == StockAdjustMode.add) {
        await _openFirstBatchDialog(medicine);
      } else {
        _showSuccess(loc.t('noBatchesYet'));
      }
      return;
    }
    final candidates = mode == StockAdjustMode.delete
        ? batches.where((b) => b.currentQuantity > 0).toList()
        : batches;
    if (candidates.isEmpty) {
      // Delete with batches on record but nothing physically left.
      _showSuccess(loc.t('noStockToDelete'));
      return;
    }

    final Batche batch;
    if (candidates.length == 1) {
      batch = candidates.single;
    } else {
      final picked = await _pickBatch(loc, candidates);
      if (picked == null) return;
      batch = picked;
    }
    if (!context.mounted) return;
    await _openAdjustDialog(medicine, batch, mode);
  }

  /// Opens the first-batch creation dialog for a batch-less
  /// medicine (its context use is synchronous on entry — no async
  /// gap) and reloads the list when a batch was created.
  Future<void> _openFirstBatchDialog(Medicine medicine) async {
    final created = await showFirstBatchDialog(
      context,
      medicineId: medicine.id,
      medicineName: medicine.name,
    );
    if (created == true) _reloadList();
  }

  /// Opens the shared adjust-stock dialog for the resolved batch
  /// (its context use is synchronous on entry — no async gap) and
  /// reloads the list when an adjustment was saved.
  Future<void> _openAdjustDialog(
    Medicine medicine,
    Batche batch,
    StockAdjustMode mode,
  ) async {
    final changed = await showAdjustStockDialog(
      context,
      medicineId: medicine.id,
      medicineName: medicine.name,
      baseUnit: medicine.baseUnit,
      batch: batch,
      mode: mode,
    );
    if (changed == true) _reloadList();
  }

  /// C-11: batch picker for multi-batch medicines. Pops with the
  /// chosen batch, or null when dismissed.
  Future<Batche?> _pickBatch(AppLocalizations loc, List<Batche> batches) {
    return showDialog<Batche>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(loc.t('selectBatch')),
        content: SizedBox(
          width: clampedDialogWidth(ctx, 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final b in batches)
                  ListTile(
                    title: Text('${loc.t('batchNumber')}: ${b.batchNumber}'),
                    subtitle: Text(
                      '${loc.t('expiry')}: ${AppFormatters.dateCalendar(expiryStringToDate(b.expiryDate))} | ${loc.t('stock')}: ${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(b.currentQuantity))}',
                    ),
                    onTap: () => Navigator.pop(ctx, b),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(loc.t('cancel')),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Automatic Selling Price: manual override (Admin only)
  // ---------------------------------------------------------------------

  /// Parses a price string EXACTLY into storage (×100) via string
  /// arithmetic — no float rounding. Null when the text is not a
  /// non-negative amount with at most 2 decimal places.
  static int? _priceTextToStorage(String text) {
    final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(text.trim());
    if (match == null) return null;
    final whole = int.tryParse(match.group(1)!);
    if (whole == null) return null;
    final fractionText = match.group(2);
    final fraction = fractionText == null
        ? 0
        : int.parse(fractionText.padRight(2, '0'));
    return whole * 100 + fraction;
  }

  void _showOverridePriceDialog(Medicine medicine) {
    final loc = AppLocalizations.of(context);
    final priceCtrl = TextEditingController(
      text: medicine.sellingPrice == 0
          ? ''
          : ScaledValueConverter.storageToMoney(
              medicine.sellingPrice,
            ).toString(),
    );
    final reasonCtrl = TextEditingController();
    String? errorText;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(loc.t('overridePriceTitle')),
          content: SizedBox(
            width: clampedDialogWidth(ctx, 440),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    medicine.name,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: priceCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: loc.t('sellingPrice'),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: reasonCtrl,
                    maxLines: 2,
                    decoration: InputDecoration(
                      labelText: '${loc.t('overridePriceReason')} *',
                    ),
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorText!,
                      style: TextStyle(color: AppColors.error, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(loc.t('cancel')),
            ),
            ElevatedButton(
              onPressed: () async {
                final storage = _priceTextToStorage(priceCtrl.text);
                if (storage == null || storage <= 0) {
                  setDlgState(() => errorText = loc.t('overridePriceInvalid'));
                  return;
                }
                if (reasonCtrl.text.trim().isEmpty) {
                  setDlgState(
                    () => errorText = loc.t('overridePriceReasonRequired'),
                  );
                  return;
                }
                try {
                  await ref
                      .read(pricingServiceProvider)
                      .overridePrice(
                        actorId: _actorId,
                        medicineId: medicine.id,
                        newPriceStorage: storage,
                        reason: reasonCtrl.text,
                      );
                  if (ctx.mounted) Navigator.pop(ctx);
                  _showSuccess(loc.t('medicineSaved'));
                } catch (e) {
                  _showError(e);
                }
              },
              child: Text(loc.t('save')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _resumeAutomaticPricing(Medicine medicine) async {
    final loc = AppLocalizations.of(context);
    final confirmed = await _confirm(
      loc.t('resumeAutomaticPricing'),
      loc.t('resumeAutomaticPricingConfirm'),
    );
    if (!confirmed) return;
    try {
      await ref
          .read(pricingServiceProvider)
          .resumeAutomaticPricing(actorId: _actorId, medicineId: medicine.id);
      _showSuccess(loc.t('medicineSaved'));
    } catch (e) {
      _showError(e);
    }
  }

  // ---------------------------------------------------------------------
  // Categories
  // ---------------------------------------------------------------------

  void _showCategoryFormDialog({Category? existing}) {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final descCtrl = TextEditingController(text: existing?.description ?? '');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          existing == null ? loc.t('addCategory') : loc.t('editCategory'),
        ),
        content: SizedBox(
          width: clampedDialogWidth(ctx, 420),
          child: Form(
            key: formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: '${loc.t('categoryName')} *',
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? loc.t('requiredField')
                        : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: descCtrl,
                    decoration: InputDecoration(
                      labelText: loc.t('description'),
                    ),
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
            onPressed: () async {
              if (!formKey.currentState!.validate()) return;
              final input = CategoryInput(
                name: nameCtrl.text,
                description: descCtrl.text,
              );
              try {
                final service = ref.read(masterDataServiceProvider);
                if (existing == null) {
                  await service.createCategory(_actorId, input);
                } else {
                  await service.updateCategory(_actorId, existing.id, input);
                }
                if (ctx.mounted) Navigator.pop(ctx);
                _showSuccess(loc.t('categorySaved'));
              } catch (e) {
                _showError(e);
              }
            },
            child: Text(loc.t('save')),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleCategoryActive(Category category) async {
    final loc = AppLocalizations.of(context);
    final activating = !category.isActive;
    final confirmed = await _confirm(
      activating ? loc.t('activate') : loc.t('deactivate'),
      activating
          ? loc.t('activateCategoryConfirm')
          : loc.t('deactivateCategoryConfirm'),
    );
    if (!confirmed) return;
    try {
      await ref
          .read(masterDataServiceProvider)
          .setCategoryActive(_actorId, category.id, activating);
      _showSuccess(
        loc.t(activating ? 'categoryActivated' : 'categoryDeactivated'),
      );
    } catch (e) {
      _showError(e);
    }
  }

  void _showManageCategoriesDialog(String pharmacyId) {
    final loc = AppLocalizations.of(context);
    final categoryDao = ref.read(categoryDaoProvider);
    // Phase E4 (finding F-2): the dialog's category stream is held in
    // a variable so the error state's Retry can recreate it; the raw
    // snapshot.error text is never shown.
    var categoriesStream = categoryDao.watchAll(pharmacyId, activeOnly: false);

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(loc.t('manageCategories')),
          content: SizedBox(
            width: clampedDialogWidth(ctx, 520),
            height: MediaQuery.sizeOf(ctx).height < 640 ? 300 : 420,
            child: StreamBuilder<List<Category>>(
              stream: categoriesStream,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return LoadErrorState(
                    onRetry: () => setDlgState(() {
                      categoriesStream = categoryDao.watchAll(
                        pharmacyId,
                        activeOnly: false,
                      );
                    }),
                  );
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final categories = snapshot.data!;
                if (categories.isEmpty) {
                  return Center(child: Text(loc.t('noCategoriesFound')));
                }
                return ListView.separated(
                  itemCount: categories.length,
                  separatorBuilder: (context, index) =>
                      const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final category = categories[index];
                    if (MediaQuery.sizeOf(context).width <
                        AppBreakpoints.mobile) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 8,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    category.name,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (!category.isActive)
                                  StatusBadge.warning(loc.t('inactive')),
                              ],
                            ),
                            if (category.description != null)
                              Text(category.description!),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                OutlinedButton.icon(
                                  icon: const Icon(
                                    Icons.edit_outlined,
                                    size: 16,
                                  ),
                                  label: Text(loc.t('edit')),
                                  onPressed: () => _showCategoryFormDialog(
                                    existing: category,
                                  ),
                                ),
                                OutlinedButton.icon(
                                  icon: Icon(
                                    category.isActive
                                        ? Icons.block_outlined
                                        : Icons.check_circle_outline,
                                    size: 16,
                                  ),
                                  label: Text(
                                    loc.t(
                                      category.isActive
                                          ? 'deactivate'
                                          : 'activate',
                                    ),
                                  ),
                                  onPressed: () =>
                                      _toggleCategoryActive(category),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    }
                    return ListTile(
                      title: Text(
                        category.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: category.description == null
                          ? null
                          : Text(
                              category.description!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!category.isActive)
                            StatusBadge.warning(loc.t('inactive')),
                          IconButton(
                            icon: const Icon(Icons.edit_outlined),
                            tooltip: loc.t('edit'),
                            onPressed: () =>
                                _showCategoryFormDialog(existing: category),
                          ),
                          IconButton(
                            icon: Icon(
                              category.isActive
                                  ? Icons.block_outlined
                                  : Icons.check_circle_outline,
                            ),
                            tooltip: loc.t(
                              category.isActive ? 'deactivate' : 'activate',
                            ),
                            onPressed: () => _toggleCategoryActive(category),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => _showCategoryFormDialog(),
              child: Text(loc.t('addCategory')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(loc.t('cancel')),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Build (C-5.3 visual redesign: presentation restructure only —
  // every dialog, handler, and service call above is unchanged)
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);
    final pharmacyId = authState.currentPharmacy?.id ?? '';
    final loc = AppLocalizations.of(context);
    // Automatic Selling Price: the override actions are Admin-only
    // (the service enforces the same permission; this only governs
    // visibility).
    final role = ref.watch(currentUserRoleProvider).valueOrNull;
    final canOverride =
        role != null &&
        AuthorizationService.roleCan(role, Permission.overrideMedicinePrice);
    // C-11: the stock actions follow the same visibility pattern —
    // shown only when the role holds adjustStock (Admin and
    // Pharmacist today); InventoryService enforces it regardless.
    final canAdjustStock =
        role != null &&
        AuthorizationService.roleCan(role, Permission.adjustStock);
    final stockAsync = ref.watch(medicineRemainingStockProvider(pharmacyId));
    final stockByMedicine = stockAsync.valueOrNull ?? const <String, int>{};

    final medicinesPanel = _buildMedicinesPanel(
      pharmacyId: pharmacyId,
      loc: loc,
      canOverride: canOverride,
      canAdjustStock: canAdjustStock,
      stockAsync: stockAsync,
      stockByMedicine: stockByMedicine,
    );
    // Phone widths: header + KPI cards + categories strip leave too
    // little height for the medicines panel in a fixed Column (the
    // panel's toolbar overflowed and the table was squeezed to a
    // sliver), so the whole page scrolls and the panel keeps a
    // usable fixed height. Tablet/desktop keep the fixed layout.
    if (MediaQuery.sizeOf(context).width < AppBreakpoints.mobile) {
      return Scaffold(
        backgroundColor: AppColors.posBackground,
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(pharmacyId, loc),
              const SizedBox(height: 16),
              _buildKpiRow(pharmacyId, loc),
              const SizedBox(height: 16),
              _buildCategoriesStrip(pharmacyId, loc),
              const SizedBox(height: 16),
              SizedBox(height: 560, child: medicinesPanel),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(pharmacyId, loc),
            const SizedBox(height: 20),
            _buildKpiRow(pharmacyId, loc),
            const SizedBox(height: 20),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (AppBreakpoints.isCompactWidth(constraints.maxWidth)) {
                    return Column(
                      children: [
                        _buildCategoriesStrip(pharmacyId, loc),
                        const SizedBox(height: 16),
                        Expanded(child: medicinesPanel),
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 280,
                        child: _buildCategoriesPanel(pharmacyId, loc),
                      ),
                      const SizedBox(width: 16),
                      Expanded(child: medicinesPanel),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(String pharmacyId, AppLocalizations loc) {
    final categoryDao = ref.watch(categoryDaoProvider);
    // The Add Medicine action needs the ACTIVE categories for the
    // form dialog — the same stream the pre-C-5.3 header used.
    return StreamBuilder<List<Category>>(
      stream: categoryDao.watchAll(pharmacyId),
      builder: (context, catSnap) {
        final categories = catSnap.data ?? [];
        // The title block must flex: with an intrinsic-width title
        // Column the action Wrap was squeezed into the remaining
        // sliver at phone widths, growing tall (huge empty space
        // above the vertically-centred title) and overflowing
        // right. Below 700 px the actions wrap under the title
        // (same pattern as the purchases header).
        final headerTitle = Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: AppColors.primary,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.medication,
                color: Colors.white,
                size: 26,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    loc.t('medicines'),
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    loc.t('medicineCatalogSubtitle'),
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
        final headerActions = <Widget>[
          OutlinedButton.icon(
            icon: const Icon(Icons.playlist_add_outlined),
            label: Text(loc.t('bulkEntry')),
            onPressed: () => context.go('/bulk-entry'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.add),
            label: Text(loc.t('newMedicine')),
            onPressed: () => _showMedicineFormDialog(categories: categories),
          ),
        ];
        return LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= 700) {
              return Row(
                children: [
                  Expanded(child: headerTitle),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 12,
                      runSpacing: 8,
                      children: headerActions,
                    ),
                  ),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                headerTitle,
                const SizedBox(height: 12),
                Wrap(spacing: 12, runSpacing: 8, children: headerActions),
              ],
            );
          },
        );
      },
    );
  }

  // ---------------------------------------------------------------------
  // KPI summary row
  // ---------------------------------------------------------------------

  Widget _buildKpiRow(String pharmacyId, AppLocalizations loc) {
    return StreamBuilder<List<MedicineWithCategory>>(
      stream: _catalogStreamFor(pharmacyId),
      builder: (context, catalogSnap) {
        return StreamBuilder<List<Category>>(
          stream: _kpiCategoriesStreamFor(pharmacyId),
          builder: (context, catSnap) {
            return FutureBuilder<List<LowStockMedicine>>(
              future: _lowStockFutureFor(pharmacyId),
              builder: (context, lowSnap) {
                final catalog = catalogSnap.data;
                final totalMedicines = catalogSnap.hasError
                    ? '—'
                    : catalog == null
                    ? '…'
                    : '${catalog.length}';
                final totalCategories = catSnap.hasError
                    ? '—'
                    : catSnap.data == null
                    ? '…'
                    : '${catSnap.data!.length}';
                final lowStock = lowSnap.hasError
                    ? '—'
                    : lowSnap.data == null
                    ? '…'
                    : '${lowSnap.data!.length}';
                String rxValue;
                String? rxSupporting;
                if (catalogSnap.hasError) {
                  rxValue = '—';
                } else if (catalog == null) {
                  rxValue = '…';
                } else {
                  final rx = catalog
                      .where(
                        (m) =>
                            m.medicine.prescriptionStatus !=
                            ControlledStatus.otc,
                      )
                      .length;
                  rxValue = '$rx';
                  final pct = catalog.isEmpty ? 0.0 : rx / catalog.length * 100;
                  rxSupporting =
                      '${pct.toStringAsFixed(1)}% ${loc.t('ofTotalMedicines')}';
                }
                final cards = <Widget>[
                  _SummaryCard(
                    icon: Icons.medication,
                    background: AppColors.kpiGreen,
                    iconColor: AppColors.tileGreenIcon,
                    label: loc.t('totalMedicines'),
                    value: totalMedicines,
                  ),
                  _SummaryCard(
                    icon: Icons.layers_outlined,
                    background: AppColors.kpiYellow,
                    iconColor: AppColors.tileYellowIcon,
                    label: loc.t('totalCategories'),
                    value: totalCategories,
                  ),
                  _SummaryCard(
                    icon: Icons.inventory_2_outlined,
                    background: AppColors.kpiBlue,
                    iconColor: AppColors.tileBlueIcon,
                    label: loc.t('lowStockItems'),
                    value: lowStock,
                  ),
                  _SummaryCard(
                    icon: Icons.warning_amber_outlined,
                    background: AppColors.kpiPurple,
                    iconColor: AppColors.tilePurpleIcon,
                    label: loc.t('prescriptionRequired'),
                    value: rxValue,
                    supportingText: rxSupporting,
                  ),
                ];
                return LayoutBuilder(
                  builder: (context, constraints) {
                    // Phone widths: the fixed-aspect grid made each
                    // cell shorter than the card content (bottom
                    // overflow, spilling values). Content-height
                    // 2 x 2 rows instead (purchases KPI pattern).
                    if (constraints.maxWidth < AppBreakpoints.mobile) {
                      return Column(
                        children: [
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: cards[0]),
                                const SizedBox(width: 12),
                                Expanded(child: cards[1]),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: cards[2]),
                                const SizedBox(width: 12),
                                Expanded(child: cards[3]),
                              ],
                            ),
                          ),
                        ],
                      );
                    }
                    if (AppBreakpoints.isCompactWidth(constraints.maxWidth)) {
                      return GridView.count(
                        crossAxisCount: 2,
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                        childAspectRatio: 2.4,
                        children: cards,
                      );
                    }
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < cards.length; i++) ...[
                            if (i > 0) const SizedBox(width: 12),
                            Expanded(child: cards[i]),
                          ],
                        ],
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  // ---------------------------------------------------------------------
  // Categories panel / strip
  // ---------------------------------------------------------------------

  static const _categoryIcons = <IconData>[
    Icons.medication_outlined,
    Icons.healing_outlined,
    Icons.favorite_outline,
    Icons.spa_outlined,
    Icons.local_pharmacy_outlined,
    Icons.science_outlined,
  ];

  void _selectCategory(String? id) {
    setState(() {
      _selectedCategoryId = id;
      _page = 1;
    });
  }

  Widget _categoriesHeading(
    String pharmacyId,
    AppLocalizations loc, {
    bool withManage = false,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            loc.t('categories'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (withManage) ...[
          TextButton.icon(
            icon: const Icon(Icons.tune_outlined, size: 18),
            label: Text(loc.t('manageCategories')),
            onPressed: () => _showManageCategoriesDialog(pharmacyId),
          ),
          const SizedBox(width: 4),
        ],
        Tooltip(
          message: loc.t('newCategory'),
          child: Material(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _showCategoryFormDialog(),
              child: const SizedBox(
                width: 32,
                height: 32,
                child: Icon(Icons.add, color: Colors.white, size: 20),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _manageCategoriesButton(String pharmacyId, AppLocalizations loc) {
    return Material(
      color: AppColors.lightEmerald,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _showManageCategoriesDialog(pharmacyId),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.tune_outlined,
                size: 18,
                color: AppColors.deepEmerald,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  loc.t('manageCategories'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.deepEmerald,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCategoriesPanel(String pharmacyId, AppLocalizations loc) {
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _categoriesHeading(pharmacyId, loc),
            const SizedBox(height: 12),
            Expanded(child: _categoriesList(pharmacyId, loc, vertical: true)),
            const SizedBox(height: 12),
            _manageCategoriesButton(pharmacyId, loc),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoriesStrip(String pharmacyId, AppLocalizations loc) {
    // Phone widths: heading + labelled Manage button + add button
    // do not share one row; Manage moves full-width under the chips.
    final phone = MediaQuery.sizeOf(context).width < AppBreakpoints.mobile;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (phone)
              Text(
                loc.t('categories'),
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              )
            else
              _categoriesHeading(pharmacyId, loc, withManage: true),
            const SizedBox(height: 10),
            if (phone)
              _categoriesList(pharmacyId, loc, vertical: false)
            else
              SizedBox(
                height: 44,
                child: _categoriesList(pharmacyId, loc, vertical: false),
              ),
            if (phone) ...[
              const SizedBox(height: 10),
              // Every action labelled and visible on phone: no
              // icon-only add button.
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(loc.t('addCategory')),
                    onPressed: () => _showCategoryFormDialog(),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.tune_outlined, size: 18),
                    label: Text(loc.t('manageCategories')),
                    onPressed: () => _showManageCategoriesDialog(pharmacyId),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _categoriesList(
    String pharmacyId,
    AppLocalizations loc, {
    required bool vertical,
  }) {
    return StreamBuilder<List<Category>>(
      stream: _categoriesStreamFor(pharmacyId),
      builder: (context, catSnap) {
        if (catSnap.hasError) {
          if (!vertical) {
            return Row(
              children: [
                const Icon(Icons.error_outline, color: AppColors.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    loc.t('loadError'),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  onPressed: _reloadCategories,
                  child: Text(loc.t('retry')),
                ),
              ],
            );
          }
          return LoadErrorState(onRetry: _reloadCategories);
        }
        if (!catSnap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final categories = catSnap.data!;
        return StreamBuilder<List<MedicineWithCategory>>(
          stream: _countsCatalogStreamFor(pharmacyId),
          builder: (context, catalogSnap) {
            String countFor(String? categoryId) {
              if (catalogSnap.hasError) return '—';
              final catalog = catalogSnap.data;
              if (catalog == null) return '…';
              if (categoryId == null) return '${catalog.length}';
              return '${catalog.where((m) => m.medicine.categoryId == categoryId).length}';
            }

            if (vertical) {
              return ListView(
                children: [
                  _categoryRow(
                    loc: loc,
                    icon: Icons.grid_view,
                    name: loc.t('allCategories'),
                    countText: countFor(null),
                    selected: _selectedCategoryId == null,
                    onTap: () => _selectCategory(null),
                  ),
                  for (var i = 0; i < categories.length; i++)
                    _categoryRow(
                      loc: loc,
                      icon: _categoryIcons[i % _categoryIcons.length],
                      name: categories[i].name,
                      countText: countFor(categories[i].id),
                      selected: _selectedCategoryId == categories[i].id,
                      inactive: !categories[i].isActive,
                      onTap: () => _selectCategory(categories[i].id),
                    ),
                ],
              );
            }
            final chips = <Widget>[
              _categoryChip(
                name: loc.t('allCategories'),
                countText: countFor(null),
                selected: _selectedCategoryId == null,
                onTap: () => _selectCategory(null),
              ),
              for (final category in categories)
                _categoryChip(
                  name: category.name,
                  countText: countFor(category.id),
                  selected: _selectedCategoryId == category.id,
                  onTap: () => _selectCategory(category.id),
                ),
            ];
            // Phone widths: every category visible (wrapped), not
            // hidden behind a horizontal scroll.
            if (MediaQuery.sizeOf(context).width < AppBreakpoints.mobile) {
              return Wrap(spacing: 0, runSpacing: 8, children: chips);
            }
            return ListView(scrollDirection: Axis.horizontal, children: chips);
          },
        );
      },
    );
  }

  Widget _categoryRow({
    required AppLocalizations loc,
    required IconData icon,
    required String name,
    required String countText,
    required bool selected,
    required VoidCallback onTap,
    bool inactive = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? AppColors.lightEmerald : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: selected ? Colors.white : AppColors.lightEmerald,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 18, color: AppColors.deepEmerald),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                      color: selected
                          ? AppColors.deepEmerald
                          : inactive
                          ? AppColors.textSecondary
                          : AppColors.textPrimary,
                    ),
                  ),
                ),
                if (inactive) ...[
                  const SizedBox(width: 6),
                  StatusBadge.warning(loc.t('inactive')),
                ],
                const SizedBox(width: 8),
                Text(
                  countText,
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _categoryChip({
    required String name,
    required String countText,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: Material(
        color: selected ? AppColors.lightEmerald : AppColors.background,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Text(
              '$name · $countText',
              style: TextStyle(
                fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                color: selected ? AppColors.deepEmerald : AppColors.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Medicines panel: toolbar + table + pagination
  // ---------------------------------------------------------------------

  Widget _buildMedicinesPanel({
    required String pharmacyId,
    required AppLocalizations loc,
    required bool canOverride,
    required bool canAdjustStock,
    required AsyncValue<Map<String, int>> stockAsync,
    required Map<String, int> stockByMedicine,
  }) {
    final phone = MediaQuery.sizeOf(context).width < AppBreakpoints.mobile;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border, width: 1),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            // Phone widths: search + fixed-width status dropdown in
            // one row squeezed both (and overflowed when the panel
            // was height-squeezed); stack them full-width instead.
            child: phone
                ? Column(
                    children: [
                      _searchField(loc),
                      const SizedBox(height: 10),
                      _statusFilterField(loc),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: _searchField(loc)),
                      const SizedBox(width: 12),
                      SizedBox(width: 170, child: _statusFilterField(loc)),
                    ],
                  ),
          ),
          Expanded(
            child: StreamBuilder<List<MedicineWithCategory>>(
              stream: _listStreamFor(pharmacyId),
              builder: (context, snapshot) {
                // Phase E4 (finding F-2): the generic error state
                // replaces the raw snapshot.error text.
                if (snapshot.hasError) {
                  return LoadErrorState(onRetry: _reloadList);
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                final all = snapshot.data!;
                // C-5.3: the status filter is display-level only,
                // applied to the snapshot the existing stream already
                // delivered (search + category still filter at the
                // DAO, unchanged).
                final displayed = _statusFilter == 'all'
                    ? all
                    : all
                          .where(
                            (m) => _statusFilter == 'active'
                                ? m.medicine.isActive
                                : !m.medicine.isActive,
                          )
                          .toList();
                if (displayed.isEmpty) {
                  return Center(child: Text(loc.t('noMedicinesFound')));
                }

                final pageCount = math.max(
                  1,
                  (displayed.length / _pageSize).ceil(),
                );
                final page = _page.clamp(1, pageCount);
                final start = (page - 1) * _pageSize;
                final end = math.min(start + _pageSize, displayed.length);
                final rows = displayed.sublist(start, end);

                return Column(
                  children: [
                    if (!phone) _tableHeader(loc),
                    Expanded(
                      child: ListView.separated(
                        itemCount: rows.length,
                        separatorBuilder: (context, index) =>
                            const Divider(height: 1),
                        itemBuilder: (context, index) => phone
                            ? _medicineCardRow(
                                context,
                                item: rows[index],
                                loc: loc,
                                pharmacyId: pharmacyId,
                                canOverride: canOverride,
                                canAdjustStock: canAdjustStock,
                                stockAsync: stockAsync,
                                stockByMedicine: stockByMedicine,
                              )
                            : _medicineRow(
                                context,
                                item: rows[index],
                                loc: loc,
                                pharmacyId: pharmacyId,
                                canOverride: canOverride,
                                canAdjustStock: canAdjustStock,
                                stockAsync: stockAsync,
                                stockByMedicine: stockByMedicine,
                              ),
                      ),
                    ),
                    _paginationFooter(
                      loc: loc,
                      page: page,
                      pageCount: pageCount,
                      total: displayed.length,
                      start: start,
                      end: end,
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _searchField(AppLocalizations loc) {
    return TextField(
      controller: _searchController,
      decoration: InputDecoration(
        hintText: loc.t('searchMedicineHint'),
        prefixIcon: const Icon(Icons.search),
        fillColor: AppColors.background,
        suffixIcon: _searchController.text.isNotEmpty
            ? IconButton(
                icon: const Icon(Icons.clear),
                tooltip: loc.t('clear'),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _page = 1);
                },
              )
            : null,
      ),
      onChanged: (_) => setState(() => _page = 1),
    );
  }

  Widget _statusFilterField(AppLocalizations loc) {
    return DropdownButtonFormField<String>(
      initialValue: _statusFilter,
      isExpanded: true,
      decoration: InputDecoration(labelText: loc.t('status')),
      items: [
        DropdownMenuItem(value: 'all', child: Text(loc.t('allStatus'))),
        DropdownMenuItem(value: 'active', child: Text(loc.t('active'))),
        DropdownMenuItem(value: 'inactive', child: Text(loc.t('inactive'))),
      ],
      onChanged: (v) {
        if (v != null) {
          setState(() {
            _statusFilter = v;
            _page = 1;
          });
        }
      },
    );
  }

  Widget _tableHeader(AppLocalizations loc) {
    Text header(String key) => Text(
      loc.t(key),
      style: const TextStyle(
        fontWeight: FontWeight.bold,
        fontSize: 12,
        color: AppColors.textMuted,
      ),
    );
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.background,
        border: Border(bottom: BorderSide(color: AppColors.border, width: 1)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(flex: 3, child: header('medicineName')),
          Expanded(flex: 2, child: header('category')),
          Expanded(flex: 2, child: header('formAndUnit')),
          Expanded(flex: 2, child: header('sellingPrice')),
          Expanded(flex: 1, child: header('stock')),
          Expanded(flex: 2, child: header('regulation')),
          Expanded(flex: 3, child: header('action')),
        ],
      ),
    );
  }

  /// Phone-width medicine row: the 7-column desktop table squeezed
  /// every cell at 360 dp, so the same data stacks as a card —
  /// name + regulation, category/form, price + stock, then the
  /// shared action buttons.
  Widget _medicineCardRow(
    BuildContext context, {
    required MedicineWithCategory item,
    required AppLocalizations loc,
    required String pharmacyId,
    required bool canOverride,
    required bool canAdjustStock,
    required AsyncValue<Map<String, int>> stockAsync,
    required Map<String, int> stockByMedicine,
  }) {
    final medicine = item.medicine;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      medicine.name,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: medicine.isActive
                            ? null
                            : AppColors.textSecondary,
                      ),
                    ),
                    if (medicine.genericName != null)
                      Text(
                        medicine.genericName!,
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // Flexible so a long regulation label ellipsizes
              // instead of overflowing the card.
              Flexible(
                flex: 2,
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: _regulationBadge(medicine, loc),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${item.category?.name ?? '-'} · '
            '${medicine.dosageForm} / ${medicine.baseUnit}',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                AppFormatters.currency(
                  ScaledValueConverter.storageToMoney(medicine.sellingPrice),
                ),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              medicine.sellingPriceIsOverride
                  ? StatusBadge.warning(loc.t('priceManualBadge'))
                  : StatusBadge.info(loc.t('priceAutoBadge')),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${loc.t('stock')}: ',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  _stockPill(medicine, stockAsync, stockByMedicine),
                ],
              ),
              if (!medicine.isActive) StatusBadge.warning(loc.t('inactive')),
            ],
          ),
          if (medicine.sellingPrice == 0 &&
              stockAsync.hasValue &&
              (stockByMedicine[medicine.id] ?? 0) <= 0) ...[
            const SizedBox(height: 4),
            Text(
              loc.t('awaitingPriceStock'),
              style: TextStyle(color: AppColors.warningText, fontSize: 11),
            ),
          ],
          const SizedBox(height: 8),
          _medicineCardActions(
            context,
            medicine: medicine,
            loc: loc,
            pharmacyId: pharmacyId,
            canOverride: canOverride,
            canAdjustStock: canAdjustStock,
          ),
        ],
      ),
    );
  }

  /// Phone-card actions: every action visible WITH its label (no
  /// icon-only buttons to guess at on a phone). Same handlers and
  /// visibility rules as the desktop icon row.
  Widget _medicineCardActions(
    BuildContext context, {
    required Medicine medicine,
    required AppLocalizations loc,
    required String pharmacyId,
    required bool canOverride,
    required bool canAdjustStock,
  }) {
    Widget action(IconData icon, String label, VoidCallback onPressed) {
      return OutlinedButton.icon(
        icon: Icon(icon, size: 16),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          visualDensity: VisualDensity.compact,
        ),
        onPressed: onPressed,
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        action(Icons.edit_outlined, loc.t('edit'), () async {
          final activeCategories = await ref
              .read(categoryDaoProvider)
              .getAll(pharmacyId);
          if (!context.mounted) return;
          _showMedicineFormDialog(
            existing: medicine,
            categories: activeCategories,
          );
        }),
        if (canOverride)
          action(
            Icons.price_change_outlined,
            loc.t('overridePrice'),
            () => _showOverridePriceDialog(medicine),
          ),
        if (canOverride && medicine.sellingPriceIsOverride)
          action(
            Icons.autorenew,
            loc.t('resumeAutomaticPricing'),
            () => _resumeAutomaticPricing(medicine),
          ),
        action(
          medicine.isActive ? Icons.block_outlined : Icons.check_circle_outline,
          loc.t(medicine.isActive ? 'deactivate' : 'activate'),
          () => _toggleMedicineActive(medicine),
        ),
        if (canAdjustStock)
          action(
            Icons.edit_note,
            loc.t('editStock'),
            () => _onStockAction(medicine, StockAdjustMode.edit),
          ),
        if (canAdjustStock)
          action(
            Icons.add_circle_outline,
            loc.t('addStock'),
            () => _onStockAction(medicine, StockAdjustMode.add),
          ),
        if (canAdjustStock)
          action(
            Icons.delete_outline,
            loc.t('deleteStock'),
            () => _onStockAction(medicine, StockAdjustMode.delete),
          ),
      ],
    );
  }

  Widget _medicineRow(
    BuildContext context, {
    required MedicineWithCategory item,
    required AppLocalizations loc,
    required String pharmacyId,
    required bool canOverride,
    required bool canAdjustStock,
    required AsyncValue<Map<String, int>> stockAsync,
    required Map<String, int> stockByMedicine,
  }) {
    final medicine = item.medicine;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        medicine.name,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: medicine.isActive
                              ? null
                              : AppColors.textSecondary,
                        ),
                      ),
                    ),
                    if (!medicine.isActive) ...[
                      const SizedBox(width: 8),
                      StatusBadge.warning(loc.t('inactive')),
                    ],
                  ],
                ),
                if (medicine.genericName != null)
                  Text(
                    medicine.genericName!,
                    style: TextStyle(color: AppColors.textMuted, fontSize: 11),
                  ),
              ],
            ),
          ),
          Expanded(flex: 2, child: Text(item.category?.name ?? '-')),
          Expanded(
            flex: 2,
            child: Text('${medicine.dosageForm} / ${medicine.baseUnit}'),
          ),
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppFormatters.currency(
                    ScaledValueConverter.storageToMoney(medicine.sellingPrice),
                  ),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                medicine.sellingPriceIsOverride
                    ? StatusBadge.warning(loc.t('priceManualBadge'))
                    : StatusBadge.info(loc.t('priceAutoBadge')),
                if (medicine.sellingPrice == 0 &&
                    stockAsync.hasValue &&
                    (stockByMedicine[medicine.id] ?? 0) <= 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    loc.t('awaitingPriceStock'),
                    style: TextStyle(
                      color: AppColors.warningText,
                      fontSize: 11,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            flex: 1,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: _stockPill(medicine, stockAsync, stockByMedicine),
            ),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: _regulationBadge(medicine, loc),
            ),
          ),
          Expanded(
            flex: 3,
            child: _medicineActions(
              context,
              medicine: medicine,
              loc: loc,
              pharmacyId: pharmacyId,
              canOverride: canOverride,
              canAdjustStock: canAdjustStock,
            ),
          ),
        ],
      ),
    );
  }

  /// The per-medicine action buttons (edit / pricing / activate /
  /// stock), shared by the desktop table row and the phone card.
  Widget _medicineActions(
    BuildContext context, {
    required Medicine medicine,
    required AppLocalizations loc,
    required String pharmacyId,
    required bool canOverride,
    required bool canAdjustStock,
  }) {
    return Wrap(
      children: [
        IconButton(
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          icon: const Icon(Icons.edit_outlined),
          tooltip: loc.t('edit'),
          onPressed: () async {
            final activeCategories = await ref
                .read(categoryDaoProvider)
                .getAll(pharmacyId);
            if (!context.mounted) return;
            _showMedicineFormDialog(
              existing: medicine,
              categories: activeCategories,
            );
          },
        ),
        if (canOverride)
          IconButton(
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            icon: const Icon(Icons.price_change_outlined),
            tooltip: loc.t('overridePrice'),
            onPressed: () => _showOverridePriceDialog(medicine),
          ),
        if (canOverride && medicine.sellingPriceIsOverride)
          IconButton(
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            icon: const Icon(Icons.autorenew),
            tooltip: loc.t('resumeAutomaticPricing'),
            onPressed: () => _resumeAutomaticPricing(medicine),
          ),
        IconButton(
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          icon: Icon(
            medicine.isActive
                ? Icons.block_outlined
                : Icons.check_circle_outline,
          ),
          tooltip: loc.t(medicine.isActive ? 'deactivate' : 'activate'),
          onPressed: () => _toggleMedicineActive(medicine),
        ),
        // C-11: stock management — the same per-batch
        // adjustment the Inventory screen performs, via
        // the shared dialog and InventoryService.adjustStock.
        // Visibility follows the adjustStock permission;
        // the service enforces it regardless.
        if (canAdjustStock)
          IconButton(
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            icon: const Icon(Icons.edit_note),
            tooltip: loc.t('editStock'),
            onPressed: () => _onStockAction(medicine, StockAdjustMode.edit),
          ),
        if (canAdjustStock)
          IconButton(
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            icon: const Icon(Icons.add_circle_outline),
            tooltip: loc.t('addStock'),
            onPressed: () => _onStockAction(medicine, StockAdjustMode.add),
          ),
        if (canAdjustStock)
          IconButton(
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            icon: const Icon(Icons.delete_outline),
            tooltip: loc.t('deleteStock'),
            onPressed: () => _onStockAction(medicine, StockAdjustMode.delete),
          ),
      ],
    );
  }

  /// C-5.3 stock pill: physical remaining stock from the existing
  /// `medicineRemainingStockProvider` (storage units). Tone follows
  /// the medicine's own reorder level: zero → error tint, at or
  /// below reorder level → warning tint, otherwise success tint.
  Widget _stockPill(
    Medicine medicine,
    AsyncValue<Map<String, int>> stockAsync,
    Map<String, int> stockByMedicine,
  ) {
    if (!stockAsync.hasValue) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Text(
          '…',
          style: TextStyle(
            color: AppColors.textMuted,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    final qtyStorage = stockByMedicine[medicine.id] ?? 0;
    final Color background;
    final Color foreground;
    if (qtyStorage == 0) {
      background = AppColors.errorContainer;
      foreground = AppColors.error;
    } else if (qtyStorage <= medicine.reorderLevel) {
      background = AppColors.warningContainer;
      foreground = AppColors.warningText;
    } else {
      background = AppColors.successContainer;
      foreground = AppColors.success;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        AppFormatters.quantity(
          ScaledValueConverter.storageToQuantity(qtyStorage),
        ),
        style: TextStyle(
          color: foreground,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  StatusBadge _regulationBadge(Medicine medicine, AppLocalizations loc) {
    final label = loc.t(medicine.prescriptionStatus.localizationKey);
    switch (medicine.prescriptionStatus) {
      case ControlledStatus.otc:
        return StatusBadge.success(label);
      case ControlledStatus.prescription:
        return StatusBadge.info(label);
      case ControlledStatus.controlled:
        return StatusBadge.warning(label);
    }
  }

  // ---------------------------------------------------------------------
  // Pagination footer
  // ---------------------------------------------------------------------

  Widget _paginationFooter({
    required AppLocalizations loc,
    required int page,
    required int pageCount,
    required int total,
    required int start,
    required int end,
  }) {
    final rangeText = loc
        .t('showingMedicinesRange')
        .replaceAll('{from}', total == 0 ? '0' : '${start + 1}')
        .replaceAll('{to}', '$end')
        .replaceAll('{total}', '$total');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border, width: 1)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final rangeLabel = Text(
            rangeText,
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
            overflow: TextOverflow.ellipsis,
          );
          final phoneFooter = constraints.maxWidth < 560;
          final controls = <Widget>[
            if (phoneFooter)
              TextButton.icon(
                icon: const Icon(Icons.chevron_left),
                label: Text(loc.t('previousPage')),
                onPressed: page > 1
                    ? () => setState(() => _page = page - 1)
                    : null,
              )
            else
              IconButton(
                icon: const Icon(Icons.chevron_left),
                tooltip: loc.t('previousPage'),
                onPressed: page > 1
                    ? () => setState(() => _page = page - 1)
                    : null,
              ),
            for (final p in _pageWindow(page, pageCount)) ...[
              if (p == null)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 2),
                  child: Text(
                    '…',
                    style: TextStyle(color: AppColors.textMuted),
                  ),
                )
              else if (p == page)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Material(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 36,
                      height: 36,
                      child: Center(
                        child: Text(
                          '$p',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              else
                TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(36, 36),
                    padding: EdgeInsets.zero,
                  ),
                  onPressed: () => setState(() => _page = p),
                  child: Text('$p'),
                ),
            ],
            if (phoneFooter)
              TextButton.icon(
                icon: const Icon(Icons.chevron_right),
                label: Text(loc.t('nextPage')),
                onPressed: page < pageCount
                    ? () => setState(() => _page = page + 1)
                    : null,
              )
            else
              IconButton(
                icon: const Icon(Icons.chevron_right),
                tooltip: loc.t('nextPage'),
                onPressed: page < pageCount
                    ? () => setState(() => _page = page + 1)
                    : null,
              ),
            const SizedBox(width: 12),
            Text(
              loc.t('itemsPerPage'),
              style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
            const SizedBox(width: 8),
            DropdownButton<int>(
              value: _pageSize,
              underline: const SizedBox.shrink(),
              items: const [
                DropdownMenuItem(value: 8, child: Text('8')),
                DropdownMenuItem(value: 16, child: Text('16')),
                DropdownMenuItem(value: 32, child: Text('32')),
              ],
              onChanged: (v) {
                if (v != null) {
                  setState(() {
                    _pageSize = v;
                    _page = 1;
                  });
                }
              },
            ),
          ];
          // Phone widths: range label on its own line and every
          // control wrapped into view — nothing hidden behind a
          // horizontal scroll. Wider layouts are unchanged.
          if (phoneFooter) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                rangeLabel,
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: controls,
                ),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: rangeLabel),
              ...controls,
            ],
          );
        },
      ),
    );
  }

  /// Page-number window: every page when there are at most 7,
  /// otherwise first/last plus the current page's neighbours, with
  /// null marking an ellipsis gap.
  List<int?> _pageWindow(int current, int count) {
    if (count <= 7) {
      return List<int?>.generate(count, (i) => i + 1);
    }
    final pages = <int>{
      1,
      count,
      current - 1,
      current,
      current + 1,
    }.where((p) => p >= 1 && p <= count).toList()..sort();
    final result = <int?>[];
    int? prev;
    for (final p in pages) {
      if (prev != null && p - prev > 1) result.add(null);
      result.add(p);
      prev = p;
    }
    return result;
  }
}

/// C-5.3 pastel summary card for the Medicines KPI row: icon tile
/// at the start, label above a prominent value, and a fixed-height
/// supporting slot so all four cards keep one height whether or not
/// a supporting line exists.
class _SummaryCard extends StatelessWidget {
  final IconData icon;
  final Color background;
  final Color iconColor;
  final String label;
  final String value;
  final String? supportingText;

  const _SummaryCard({
    required this.icon,
    required this.background,
    required this.iconColor,
    required this.label,
    required this.value,
    this.supportingText,
  });

  @override
  Widget build(BuildContext context) {
    // Phone widths get tighter padding/icon so the label and the
    // supporting line keep usable text width in a half-screen card.
    final phone = MediaQuery.sizeOf(context).width < AppBreakpoints.mobile;
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.black.withValues(alpha: 0.04)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        padding: EdgeInsets.all(phone ? 12 : 16),
        child: Row(
          children: [
            Container(
              width: phone ? 36 : 44,
              height: phone ? 36 : 44,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: phone ? 19 : 22, color: iconColor),
            ),
            SizedBox(width: phone ? 8 : 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      value,
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 16),
                    child: supportingText == null
                        ? null
                        : Text(
                            supportingText!,
                            maxLines: phone ? 2 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.textMuted,
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
