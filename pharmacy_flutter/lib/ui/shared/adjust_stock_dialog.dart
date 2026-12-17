import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/pharmacy_time.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../../data/database/database.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/inventory_service.dart';
import 'error_messages.dart';
import 'responsive.dart';

/// How the shared stock-adjustment dialog is opened (C-11).
///
/// All three modes run the exact same mutation —
/// [IInventoryService.adjustStock] — and differ only in how the new
/// physical quantity is derived and how the dialog presents itself:
/// - [edit]: the quantity field is prefilled with the batch's current
///   quantity and the entered value becomes the new quantity (the
///   original Inventory-page behaviour).
/// - [add]: the quantity field starts empty and the entered value is
///   ADDED to the batch's current quantity.
/// - [delete]: no quantity field; the batch's remaining stock is
///   written off to zero after an explicit warning.
enum StockAdjustMode { edit, add, delete }

/// Shared stock-adjustment dialog (C-11): extracted from the Inventory
/// page's private `_showAdjustStockDialog` so the Inventory page and
/// the Medicines & Categories page run ONE implementation of the
/// stock-adjustment flow — same validation, same adjustment types,
/// same service call, same ledger/repricing side effects.
///
/// Returns true when an adjustment was saved, false when the user
/// cancelled or dismissed the dialog without saving.
Future<bool> showAdjustStockDialog(
  BuildContext context, {
  required String medicineId,
  required String medicineName,
  required String baseUnit,
  required Batche batch,
  StockAdjustMode mode = StockAdjustMode.edit,
}) async {
  // Read the providers BEFORE opening the dialog: the dialog's own
  // context is not a Consumer, so everything it needs is captured
  // here from the caller's scope.
  final container = ProviderScope.containerOf(context);
  final inventoryService = container.read(inventoryServiceProvider);
  final authState = container.read(authStateProvider);

  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _AdjustStockDialog(
      inventoryService: inventoryService,
      pharmacyId: authState.currentPharmacy?.id ?? '',
      userId: authState.currentUser?.id ?? '',
      medicineId: medicineId,
      medicineName: medicineName,
      baseUnit: baseUnit,
      batch: batch,
      mode: mode,
    ),
  );
  return saved ?? false;
}

/// The adjustment dialog as a StatefulWidget so its text controllers
/// live and die with the widget itself: [State.dispose] runs only
/// once the route has fully left the tree, whereas disposing
/// controllers as soon as the showDialog future completes races the
/// exit animation (the fields are still built during it) and throws
/// "used after being disposed".
class _AdjustStockDialog extends StatefulWidget {
  final IInventoryService inventoryService;
  final String pharmacyId;
  final String userId;
  final String medicineId;
  final String medicineName;
  final String baseUnit;
  final Batche batch;
  final StockAdjustMode mode;

  const _AdjustStockDialog({
    required this.inventoryService,
    required this.pharmacyId,
    required this.userId,
    required this.medicineId,
    required this.medicineName,
    required this.baseUnit,
    required this.batch,
    required this.mode,
  });

  @override
  State<_AdjustStockDialog> createState() => _AdjustStockDialogState();
}

class _AdjustStockDialogState extends State<_AdjustStockDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _qtyCtrl;
  final _reasonCtrl = TextEditingController();
  var _selectedType = InventoryTransactionType.adjustment;
  var _saving = false;

  double get _currentQuantity =>
      ScaledValueConverter.storageToQuantity(widget.batch.currentQuantity);

  @override
  void initState() {
    super.initState();
    _qtyCtrl = TextEditingController(
      text: widget.mode == StockAdjustMode.edit
          ? _currentQuantity.toString()
          : '',
    );
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _save(AppLocalizations loc) async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    final double newPhysicalQuantity;
    switch (widget.mode) {
      case StockAdjustMode.edit:
        newPhysicalQuantity = double.parse(_qtyCtrl.text.trim());
      case StockAdjustMode.add:
        newPhysicalQuantity =
            _currentQuantity + double.parse(_qtyCtrl.text.trim());
      case StockAdjustMode.delete:
        newPhysicalQuantity = 0;
    }
    try {
      await widget.inventoryService.adjustStock(
        pharmacyId: widget.pharmacyId,
        medicineId: widget.medicineId,
        batchId: widget.batch.id,
        newPhysicalQuantity: newPhysicalQuantity,
        type: _selectedType,
        reason: _reasonCtrl.text.trim(),
        userId: widget.userId,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      // The dialog stays open so the user can fix the problem and
      // retry; the error is reported as a SnackBar.
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(localizedErrorMessage(loc, e)),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final batch = widget.batch;
    final mode = widget.mode;
    final title = switch (mode) {
      StockAdjustMode.edit => '${loc.t('adjustStock')}: ${widget.medicineName}',
      StockAdjustMode.add => '${loc.t('addStock')}: ${widget.medicineName}',
      StockAdjustMode.delete =>
        '${loc.t('deleteStock')}: ${widget.medicineName}',
    };
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: clampedDialogWidth(context, 440),
        child: Form(
          key: _formKey,
          // Scrollable dialog body — with the expired-batch warning
          // shown, this form is tall enough to push its actions off
          // a short viewport.
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // An expired batch stays unusable no matter how it is
                // adjusted — warn, but never block a legitimate
                // correction or write-off.
                if (PharmacyTime.classifyExpiry(batch.expiryDate) ==
                    BatchExpiryClass.expired) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.warningContainer,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.warningText),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.warning_amber_rounded,
                          color: AppColors.warningText,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: Text(loc.t('expiredBatchWarning'))),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                Text('${loc.t('batchNumber')}: ${batch.batchNumber}'),
                Text(
                  '${loc.t('currentStock')}: ${AppFormatters.quantity(_currentQuantity)} ${widget.baseUnit}',
                ),
                if (mode == StockAdjustMode.delete) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.error),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.error_outline,
                          color: AppColors.error,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: Text(loc.t('deleteStockWarning'))),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                DropdownButtonFormField<InventoryTransactionType>(
                  initialValue: _selectedType,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: loc.t('adjustmentType'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: InventoryTransactionType.adjustment,
                      child: Text(
                        loc.t('inventoryAdjustment'),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: InventoryTransactionType.damage,
                      child: Text(
                        loc.t('physicalDamage'),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: InventoryTransactionType.expiry,
                      child: Text(
                        loc.t('expiredDamaged'),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _selectedType = v);
                  },
                ),
                if (mode != StockAdjustMode.delete) ...[
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _qtyCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: mode == StockAdjustMode.add
                          ? '${loc.t('quantityToAdd')} *'
                          : '${loc.t('actualQuantity')} *',
                    ),
                    validator: (v) {
                      final parsed = double.tryParse((v ?? '').trim());
                      if (parsed == null) return loc.t('validNumber');
                      // Add mode must increase the stock; edit mode
                      // keeps the original contract — any parseable
                      // value reaches the service, which rejects
                      // negatives itself.
                      if (mode == StockAdjustMode.add && parsed <= 0) {
                        return loc.t('validNumber');
                      }
                      return null;
                    },
                  ),
                ],
                const SizedBox(height: 12),
                TextFormField(
                  controller: _reasonCtrl,
                  decoration: InputDecoration(
                    labelText: '${loc.t('adjustmentReason')} *',
                  ),
                  validator: (v) => v == null || v.trim().isEmpty
                      ? loc.t('adjustmentReasonRequired')
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: Text(loc.t('cancel')),
        ),
        ElevatedButton(
          style: mode == StockAdjustMode.delete
              ? ElevatedButton.styleFrom(
                  backgroundColor: AppColors.error,
                  foregroundColor: Colors.white,
                )
              : null,
          onPressed: _saving ? null : () => _save(loc),
          child: Text(
            mode == StockAdjustMode.delete
                ? loc.t('deleteStock')
                : loc.t('saveCorrection'),
          ),
        ),
      ],
    );
  }
}

/// First-batch creation dialog (C-11): opened by Add Stock on a
/// medicine that has no batches yet. Collects exactly the fields a
/// batch carries in this architecture — batch number, expiry date,
/// initial quantity, purchase price per unit (batches have no
/// supplier; suppliers belong to purchase orders) — and creates the
/// batch through [IInventoryService.createBatch], which applies the
/// existing validation, ledger and repricing rules in one
/// transaction.
///
/// Returns true when the batch was created.
Future<bool> showFirstBatchDialog(
  BuildContext context, {
  required String medicineId,
  required String medicineName,
}) async {
  final container = ProviderScope.containerOf(context);
  final inventoryService = container.read(inventoryServiceProvider);
  final authState = container.read(authStateProvider);

  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _FirstBatchDialog(
      inventoryService: inventoryService,
      pharmacyId: authState.currentPharmacy?.id ?? '',
      userId: authState.currentUser?.id ?? '',
      medicineId: medicineId,
      medicineName: medicineName,
    ),
  );
  return saved ?? false;
}

class _FirstBatchDialog extends StatefulWidget {
  final IInventoryService inventoryService;
  final String pharmacyId;
  final String userId;
  final String medicineId;
  final String medicineName;

  const _FirstBatchDialog({
    required this.inventoryService,
    required this.pharmacyId,
    required this.userId,
    required this.medicineId,
    required this.medicineName,
  });

  @override
  State<_FirstBatchDialog> createState() => _FirstBatchDialogState();
}

class _FirstBatchDialogState extends State<_FirstBatchDialog> {
  final _formKey = GlobalKey<FormState>();
  final _batchNumberCtrl = TextEditingController();
  final _expiryCtrl = TextEditingController();
  final _quantityCtrl = TextEditingController();
  final _priceCtrl = TextEditingController();
  var _saving = false;

  @override
  void dispose() {
    _batchNumberCtrl.dispose();
    _expiryCtrl.dispose();
    _quantityCtrl.dispose();
    _priceCtrl.dispose();
    super.dispose();
  }

  /// The same strict canonical-date rule the batch-expiry
  /// correction flow validates with (and the service re-checks):
  /// exactly `yyyy-MM-dd` AND a real calendar date.
  static bool _isStrictExpiryDate(String text) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) return false;
    try {
      return dateToExpiryString(DateTime.parse(text)) == text;
    } on Object {
      return false;
    }
  }

  Future<void> _save(AppLocalizations loc) async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      await widget.inventoryService.createBatch(
        pharmacyId: widget.pharmacyId,
        medicineId: widget.medicineId,
        batchNumber: _batchNumberCtrl.text.trim(),
        expiryDate: _expiryCtrl.text.trim(),
        quantity: double.parse(_quantityCtrl.text.trim()),
        purchasePrice: double.parse(_priceCtrl.text.trim()),
        userId: widget.userId,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(localizedErrorMessage(loc, e)),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return AlertDialog(
      title: Text('${loc.t('createFirstBatch')}: ${widget.medicineName}'),
      content: SizedBox(
        width: clampedDialogWidth(context, 440),
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: _batchNumberCtrl,
                  decoration: InputDecoration(
                    labelText: '${loc.t('batchNumber')} *',
                  ),
                  validator: (v) => v == null || v.trim().isEmpty
                      ? loc.t('batchNumberRequired')
                      : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _expiryCtrl,
                  keyboardType: TextInputType.datetime,
                  decoration: InputDecoration(
                    labelText: '${loc.t('expiryDate')} *',
                    suffixIcon: IconButton(
                      tooltip: loc.t('expiryDate'),
                      icon: const Icon(Icons.calendar_today_outlined),
                      onPressed: () async {
                        final text = _expiryCtrl.text.trim();
                        var initial = DateTime.now().add(
                          const Duration(days: 365),
                        );
                        if (_isStrictExpiryDate(text)) {
                          initial = expiryStringToDate(text);
                        }
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: initial,
                          firstDate: DateTime(2000),
                          lastDate: DateTime(2100),
                        );
                        if (picked != null) {
                          _expiryCtrl.text = dateToExpiryString(picked);
                        }
                      },
                    ),
                  ),
                  validator: (v) => v == null || !_isStrictExpiryDate(v.trim())
                      ? loc.t('expiryDateInvalid')
                      : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _quantityCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: '${loc.t('initialQuantity')} *',
                  ),
                  validator: (v) {
                    final parsed = double.tryParse((v ?? '').trim());
                    if (parsed == null || parsed <= 0) {
                      return loc.t('validNumber');
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _priceCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: '${loc.t('purchasePrice')} *',
                  ),
                  validator: (v) {
                    final parsed = double.tryParse((v ?? '').trim());
                    if (parsed == null || parsed < 0) {
                      return loc.t('validNumber');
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
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: Text(loc.t('cancel')),
        ),
        ElevatedButton(
          onPressed: _saving ? null : () => _save(loc),
          child: Text(loc.t('addStock')),
        ),
      ],
    );
  }
}
