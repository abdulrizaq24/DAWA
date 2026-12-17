import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/pharmacy_runtime_config.dart';
import '../../core/utils/pharmacy_time.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../../data/daos/medicine_dao.dart';
import '../../data/daos/purchase_dao.dart';
import '../../data/database/database.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/master_data_service.dart';
import '../../services/purchase_service.dart';
import '../shared/cancel_confirmation_dialog.dart';
import '../shared/error_messages.dart';
import '../shared/load_error_state.dart';
import '../shared/responsive.dart';
import '../shared/status_badge.dart';
import '../shared/status_presentation.dart';

class PurchasesPage extends ConsumerStatefulWidget {
  const PurchasesPage({super.key});

  @override
  ConsumerState<PurchasesPage> createState() => _PurchasesPageState();
}

class _PurchasesPageState extends ConsumerState<PurchasesPage> {
  // Phase E4 (finding F-2): the PO list stream is held in state so
  // its error state's Retry can recreate it — previously a stream
  // error left the list on a spinner forever.
  Stream<List<PurchaseWithDetails>>? _poStream;
  String? _poPharmacyId;

  // C-5.5 presentation state: client-side filters over the PO
  // snapshot the stream already loaded (search text, status, date
  // range). They never re-query, never touch the stream, and never
  // affect the KPI counts, which are computed over the full list.
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';
  PurchaseStatus? _statusFilter;
  _PoDateRange _dateRange = _PoDateRange.all;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Stream<List<PurchaseWithDetails>> _poStreamFor(String pharmacyId) {
    if (_poStream == null || _poPharmacyId != pharmacyId) {
      _poPharmacyId = pharmacyId;
      _poStream = ref.read(purchaseDaoProvider).watchAll(pharmacyId);
    }
    return _poStream!;
  }

  void _reloadPoList() {
    setState(() {
      _poStream = null;
    });
  }

  void _showSuccess(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.primary),
    );
  }

  void _showError(BuildContext context, Object error) {
    if (!context.mounted) return;
    final message = localizedErrorMessage(AppLocalizations.of(context), error);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.error),
    );
  }

  Future<bool> _confirm(
    BuildContext context,
    String title,
    String message,
  ) async {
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

  void _showSupplierFormDialog(
    BuildContext context,
    WidgetRef ref, {
    Supplier? existing,
  }) {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final contactCtrl = TextEditingController(
      text: existing?.contactPerson ?? '',
    );
    final phoneCtrl = TextEditingController(text: existing?.phone ?? '');
    final emailCtrl = TextEditingController(text: existing?.email ?? '');
    final addressCtrl = TextEditingController(text: existing?.address ?? '');
    final notesCtrl = TextEditingController(text: existing?.notes ?? '');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          existing == null ? loc.t('addSupplier') : loc.t('editSupplier'),
        ),
        content: SizedBox(
          width: clampedDialogWidth(ctx, 460),
          child: Form(
            key: formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: '${loc.t('distributorName')} *',
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? loc.t('requiredField')
                        : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: contactCtrl,
                    decoration: InputDecoration(
                      labelText: loc.t('contactPerson'),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (MediaQuery.sizeOf(ctx).width < AppBreakpoints.mobile) ...[
                    TextFormField(
                      controller: phoneCtrl,
                      decoration: InputDecoration(labelText: loc.t('phone')),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: emailCtrl,
                      decoration: InputDecoration(labelText: loc.t('email')),
                    ),
                  ] else
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: phoneCtrl,
                            decoration: InputDecoration(
                              labelText: loc.t('phone'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            controller: emailCtrl,
                            decoration: InputDecoration(
                              labelText: loc.t('email'),
                            ),
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: addressCtrl,
                    decoration: InputDecoration(labelText: loc.t('address')),
                  ),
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
              final actorId = ref.read(authStateProvider).currentUser?.id ?? '';
              final input = SupplierInput(
                name: nameCtrl.text,
                contactPerson: contactCtrl.text,
                phone: phoneCtrl.text,
                email: emailCtrl.text,
                address: addressCtrl.text,
                notes: notesCtrl.text,
              );
              try {
                final service = ref.read(masterDataServiceProvider);
                if (existing == null) {
                  await service.createSupplier(actorId, input);
                } else {
                  await service.updateSupplier(actorId, existing.id, input);
                }
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) {
                  _showSuccess(context, loc.t('supplierSaved'));
                }
              } catch (e) {
                if (context.mounted) _showError(context, e);
              }
            },
            child: Text(loc.t('save')),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleSupplierActive(
    BuildContext context,
    WidgetRef ref,
    Supplier supplier,
  ) async {
    final loc = AppLocalizations.of(context);
    final activating = !supplier.isActive;
    final confirmed = await _confirm(
      context,
      activating ? loc.t('activate') : loc.t('deactivate'),
      activating
          ? loc.t('activateSupplierConfirm')
          : loc.t('deactivateSupplierConfirm'),
    );
    if (!confirmed) return;
    try {
      final actorId = ref.read(authStateProvider).currentUser?.id ?? '';
      await ref
          .read(masterDataServiceProvider)
          .setSupplierActive(actorId, supplier.id, activating);
      if (!context.mounted) return;
      _showSuccess(
        context,
        loc.t(activating ? 'supplierActivated' : 'supplierDeactivated'),
      );
    } catch (e) {
      if (context.mounted) _showError(context, e);
    }
  }

  void _showManageSuppliersDialog(BuildContext context, WidgetRef ref) {
    final loc = AppLocalizations.of(context);
    final pharmacyId = ref.read(authStateProvider).currentPharmacy?.id ?? '';
    final supplierDao = ref.read(supplierDaoProvider);
    final searchCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(loc.t('manageSuppliers')),
          content: SizedBox(
            width: clampedDialogWidth(ctx, 560),
            height: MediaQuery.sizeOf(ctx).height < 700 ? 340 : 460,
            child: Column(
              children: [
                TextField(
                  controller: searchCtrl,
                  decoration: InputDecoration(
                    hintText: loc.t('searchSupplierHint'),
                    prefixIcon: const Icon(Icons.search),
                  ),
                  onChanged: (_) => setDlgState(() {}),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: StreamBuilder<List<Supplier>>(
                    stream: supplierDao.watchAll(pharmacyId, activeOnly: false),
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return Center(
                          child: Text(
                            localizedErrorMessage(loc, snapshot.error!),
                          ),
                        );
                      }
                      if (!snapshot.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final term = searchCtrl.text.trim().toLowerCase();
                      final suppliers = snapshot.data!
                          .where(
                            (s) =>
                                term.isEmpty ||
                                s.name.toLowerCase().contains(term) ||
                                (s.contactPerson?.toLowerCase().contains(
                                      term,
                                    ) ??
                                    false),
                          )
                          .toList();
                      if (suppliers.isEmpty) {
                        return Center(child: Text(loc.t('noSuppliersFound')));
                      }
                      return ListView.separated(
                        itemCount: suppliers.length,
                        separatorBuilder: (context, index) =>
                            const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final supplier = suppliers[index];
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
                                          supplier.name,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      if (!supplier.isActive)
                                        StatusBadge.warning(loc.t('inactive')),
                                    ],
                                  ),
                                  Text(
                                    [
                                      if (supplier.contactPerson != null)
                                        supplier.contactPerson!,
                                      if (supplier.phone != null)
                                        supplier.phone!,
                                    ].join(' \u2022 '),
                                  ),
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
                                        onPressed: () =>
                                            _showSupplierFormDialog(
                                              context,
                                              ref,
                                              existing: supplier,
                                            ),
                                      ),
                                      OutlinedButton.icon(
                                        icon: Icon(
                                          supplier.isActive
                                              ? Icons.block_outlined
                                              : Icons.check_circle_outline,
                                          size: 16,
                                        ),
                                        label: Text(
                                          loc.t(
                                            supplier.isActive
                                                ? 'deactivate'
                                                : 'activate',
                                          ),
                                        ),
                                        onPressed: () => _toggleSupplierActive(
                                          context,
                                          ref,
                                          supplier,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          }
                          return ListTile(
                            title: Text(
                              supplier.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              [
                                if (supplier.contactPerson != null)
                                  supplier.contactPerson!,
                                if (supplier.phone != null) supplier.phone!,
                              ].join(' • '),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!supplier.isActive)
                                  StatusBadge.warning(loc.t('inactive')),
                                IconButton(
                                  icon: const Icon(Icons.edit_outlined),
                                  tooltip: loc.t('edit'),
                                  onPressed: () => _showSupplierFormDialog(
                                    context,
                                    ref,
                                    existing: supplier,
                                  ),
                                ),
                                IconButton(
                                  icon: Icon(
                                    supplier.isActive
                                        ? Icons.block_outlined
                                        : Icons.check_circle_outline,
                                  ),
                                  tooltip: loc.t(
                                    supplier.isActive
                                        ? 'deactivate'
                                        : 'activate',
                                  ),
                                  onPressed: () => _toggleSupplierActive(
                                    context,
                                    ref,
                                    supplier,
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => _showSupplierFormDialog(context, ref),
              child: Text(loc.t('addSupplier')),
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

  void _showReceiveGoodsDialog(
    BuildContext context,
    WidgetRef ref,
    PurchaseWithDetails purchase,
  ) {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final receiptNumCtrl = TextEditingController();
    final List<_ReceiveRowData> receiveRows = purchase.items.map((it) {
      return _ReceiveRowData(
        purchaseItem: it,
        batchCtrl: TextEditingController(),
        expiryDate: DateTime.now().add(const Duration(days: 365)),
        qtyCtrl: TextEditingController(
          text: ScaledValueConverter.storageToQuantity(
            it.item.orderedQuantity,
          ).toString(),
        ),
        costCtrl: TextEditingController(
          text: ScaledValueConverter.storageToMoney(
            it.item.unitCost,
          ).toString(),
        ),
      );
    }).toList();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(
            '${loc.t('receiveGoodsTitle')} ${purchase.purchase.purchaseNumber}',
          ),
          content: SizedBox(
            // Phase E8 (finding F-14): the fixed 700 px width
            // overflowed viewports narrower than ~740 px; clamp to
            // the viewport (unchanged on roomy screens).
            width: clampedDialogWidth(ctx, 700),
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFormField(
                      controller: receiptNumCtrl,
                      decoration: InputDecoration(
                        labelText: '${loc.t('deliveryNote')} *',
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? loc.t('required')
                          : null,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      loc.t('receiveItemsTitle'),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    ...receiveRows.map((row) {
                      return Card(
                        margin: const EdgeInsets.symmetric(vertical: 6),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${row.purchaseItem.medicine.name} (${loc.t('orderedQty')}: ${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(row.purchaseItem.item.orderedQuantity))})',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 8),
                              if (MediaQuery.sizeOf(ctx).width <
                                  AppBreakpoints.mobile) ...[
                                TextFormField(
                                  controller: row.batchCtrl,
                                  decoration: InputDecoration(
                                    labelText: '${loc.t('batchNo')} *',
                                  ),
                                  validator: (v) =>
                                      v == null || v.trim().isEmpty
                                      ? loc.t('required')
                                      : null,
                                ),
                                const SizedBox(height: 12),
                                InkWell(
                                  onTap: () async {
                                    final picked = await showDatePicker(
                                      context: ctx,
                                      initialDate: row.expiryDate,
                                      firstDate: DateTime.now(),
                                      lastDate: DateTime(2040),
                                    );
                                    if (picked != null) {
                                      setDlgState(
                                        () => row.expiryDate = picked,
                                      );
                                    }
                                  },
                                  child: InputDecorator(
                                    decoration: InputDecoration(
                                      labelText: '${loc.t('expDate')} *',
                                    ),
                                    child: Text(
                                      AppFormatters.dateCalendar(
                                        row.expiryDate,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextFormField(
                                        controller: row.qtyCtrl,
                                        keyboardType: TextInputType.number,
                                        decoration: InputDecoration(
                                          labelText: '${loc.t('quantity')} *',
                                        ),
                                        validator: (v) =>
                                            double.tryParse(v ?? '') == null
                                            ? loc.t('validNumber')
                                            : null,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      flex: 2,
                                      child: TextFormField(
                                        controller: row.costCtrl,
                                        keyboardType: TextInputType.number,
                                        decoration: InputDecoration(
                                          labelText:
                                              '${loc.t('purchasePrice')} (${PharmacyRuntimeConfig.currencyCode}) *',
                                        ),
                                        validator: (v) =>
                                            double.tryParse(v ?? '') == null
                                            ? loc.t('validNumber')
                                            : null,
                                      ),
                                    ),
                                  ],
                                ),
                              ] else
                                Row(
                                  children: [
                                    Expanded(
                                      flex: 2,
                                      child: TextFormField(
                                        controller: row.batchCtrl,
                                        decoration: InputDecoration(
                                          labelText: '${loc.t('batchNo')} *',
                                        ),
                                        validator: (v) =>
                                            v == null || v.trim().isEmpty
                                            ? loc.t('required')
                                            : null,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      flex: 2,
                                      child: InkWell(
                                        onTap: () async {
                                          final picked = await showDatePicker(
                                            context: ctx,
                                            initialDate: row.expiryDate,
                                            firstDate: DateTime.now(),
                                            lastDate: DateTime(2040),
                                          );
                                          if (picked != null) {
                                            setDlgState(
                                              () => row.expiryDate = picked,
                                            );
                                          }
                                        },
                                        child: InputDecorator(
                                          decoration: InputDecoration(
                                            labelText: '${loc.t('expDate')} *',
                                          ),
                                          child: Text(
                                            AppFormatters.dateCalendar(
                                              row.expiryDate,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextFormField(
                                        controller: row.qtyCtrl,
                                        keyboardType: TextInputType.number,
                                        decoration: InputDecoration(
                                          labelText: '${loc.t('quantity')} *',
                                        ),
                                        validator: (v) =>
                                            double.tryParse(v ?? '') == null
                                            ? loc.t('validNumber')
                                            : null,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      flex: 2,
                                      child: TextFormField(
                                        controller: row.costCtrl,
                                        keyboardType: TextInputType.number,
                                        decoration: InputDecoration(
                                          labelText:
                                              '${loc.t('purchasePrice')} (${PharmacyRuntimeConfig.currencyCode}) *',
                                        ),
                                        validator: (v) =>
                                            double.tryParse(v ?? '') == null
                                            ? loc.t('validNumber')
                                            : null,
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      );
                    }),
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
                final authState = ref.read(authStateProvider);
                final pharmacyId = authState.currentPharmacy?.id ?? '';
                final userId = authState.currentUser?.id ?? '';

                final purchaseService = ref.read(purchaseServiceProvider);
                final receiveInputs = receiveRows.map((r) {
                  return ReceiveItemInput(
                    purchaseItemId: r.purchaseItem.item.id,
                    medicineId: r.purchaseItem.medicine.id,
                    batchNumber: r.batchCtrl.text.trim(),
                    expiryDate: r.expiryDate,
                    quantityReceived: double.parse(r.qtyCtrl.text.trim()),
                    unitCost: double.parse(r.costCtrl.text.trim()),
                  );
                }).toList();

                try {
                  await purchaseService.receiveGoods(
                    purchaseId: purchase.purchase.id,
                    pharmacyId: pharmacyId,
                    receiptNumber: receiptNumCtrl.text.trim(),
                    receivedById: userId,
                    items: receiveInputs,
                  );
                  if (context.mounted) Navigator.pop(ctx);
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(localizedErrorMessage(loc, e)),
                        backgroundColor: AppColors.error,
                      ),
                    );
                  }
                }
              },
              child: Text(loc.t('saveAndAddStock')),
            ),
          ],
        ),
      ),
    );
  }

  /// Purchase-order cancellation is Admin-only
  /// (Permission.cancelPurchaseOrder). The button is hidden for other
  /// roles as a UI safeguard — the service layer re-authorizes every
  /// call, so visibility is never the only protection. The dialog
  /// collects the mandatory reason; the list is stream-driven and
  /// refreshes automatically after a successful cancellation.
  Future<void> _cancelPurchaseOrder(
    BuildContext context,
    WidgetRef ref,
    PurchaseWithDetails purchase,
  ) async {
    final loc = AppLocalizations.of(context);
    final reason = await showCancelConfirmationDialog(
      context: context,
      title: loc.t('cancelPurchaseOrder'),
      message: loc.t('cancelPurchaseOrderMessage'),
    );
    if (reason == null || !context.mounted) return;

    final authState = ref.read(authStateProvider);
    final userId = authState.currentUser?.id ?? '';

    try {
      await ref
          .read(purchaseServiceProvider)
          .cancelPurchaseOrder(
            purchaseId: purchase.purchase.id,
            cancelledById: userId,
            reason: reason,
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(loc.t('purchaseOrderCancelledSuccess')),
            backgroundColor: AppColors.primary,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(localizedErrorMessage(loc, e)),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  void _showCreatePoDialog(
    BuildContext context,
    WidgetRef ref,
    List<Supplier> suppliers,
    List<MedicineWithCategory> medicines,
  ) {
    final loc = AppLocalizations.of(context);
    if (suppliers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.t('supplierAddedFirst')),
          backgroundColor: AppColors.warning,
        ),
      );
      return;
    }
    if (medicines.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.t('medicineAddedFirst')),
          backgroundColor: AppColors.warning,
        ),
      );
      return;
    }

    final formKey = GlobalKey<FormState>();
    String selectedSupplierId = suppliers.first.id;
    String selectedMedicineId = medicines.first.medicine.id;
    final qtyCtrl = TextEditingController(text: '10');
    final costCtrl = TextEditingController(text: '10000');

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(loc.t('purchaseOrder')),
          content: SizedBox(
            width: clampedDialogWidth(ctx, 500),
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: selectedSupplierId,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: '${loc.t('supplier')} *',
                      ),
                      items: suppliers.map((s) {
                        return DropdownMenuItem(
                          value: s.id,
                          child: Text(s.name),
                        );
                      }).toList(),
                      onChanged: (v) {
                        if (v != null) {
                          setDlgState(() => selectedSupplierId = v);
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: selectedMedicineId,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: '${loc.t('orderedMedicine')} *',
                      ),
                      items: medicines.map((m) {
                        return DropdownMenuItem(
                          value: m.medicine.id,
                          child: Text(
                            '${m.medicine.name} (${m.medicine.dosageForm})',
                          ),
                        );
                      }).toList(),
                      onChanged: (v) {
                        if (v != null) {
                          setDlgState(() => selectedMedicineId = v);
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: qtyCtrl,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: '${loc.t('quantity')} *',
                            ),
                            validator: (v) => double.tryParse(v ?? '') == null
                                ? loc.t('validNumber')
                                : null,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            controller: costCtrl,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText:
                                  '${loc.t('estPurchasePrice')} (${PharmacyRuntimeConfig.currencyCode}) *',
                            ),
                            validator: (v) => double.tryParse(v ?? '') == null
                                ? loc.t('validNumber')
                                : null,
                          ),
                        ),
                      ],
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
                final authState = ref.read(authStateProvider);
                final pharmacyId = authState.currentPharmacy?.id ?? '';
                final userId = authState.currentUser?.id ?? '';

                final purchaseService = ref.read(purchaseServiceProvider);
                await purchaseService.createPurchaseOrder(
                  pharmacyId: pharmacyId,
                  supplierId: selectedSupplierId,
                  createdById: userId,
                  items: [
                    CreatePurchaseItemInput(
                      medicineId: selectedMedicineId,
                      orderedQuantity: double.parse(qtyCtrl.text.trim()),
                      unitCost: double.parse(costCtrl.text.trim()),
                    ),
                  ],
                );
                if (context.mounted) Navigator.pop(ctx);
              },
              child: Text(loc.t('savePo')),
            ),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------------
  // C-5.5 presentation helpers: KPI row, filter toolbar, and the
  // client-side filter itself. Everything below reads only the PO
  // snapshot the existing stream delivered — no new data access.
  // -------------------------------------------------------------------

  /// Pharmacy-local ms bounds for the selected date-range preset,
  /// via [PharmacyTime] — the same pharmacy calendar the reports
  /// page uses (Completion Phase B), so "today" / "last 7 days" /
  /// "this month" mean whole pharmacy-local calendar days here too.
  /// Null = unbounded (All Dates).
  ({int startMs, int endMs})? _dateRangeBounds() => switch (_dateRange) {
    _PoDateRange.all => null,
    _PoDateRange.today => PharmacyTime.todayRangeMs(),
    _PoDateRange.last7Days => PharmacyTime.daysRangeMs(7),
    _PoDateRange.last30Days => PharmacyTime.daysRangeMs(30),
    _PoDateRange.thisMonth => _thisMonthRangeMs(),
  };

  ({int startMs, int endMs}) _thisMonthRangeMs() {
    final location = PharmacyTime.location;
    final nowLocal = PharmacyTime.toLocal(DateTime.now());
    final start = tz.TZDateTime(location, nowLocal.year, nowLocal.month, 1);
    final end = tz.TZDateTime(location, nowLocal.year, nowLocal.month + 1, 1);
    return (
      startMs: start.millisecondsSinceEpoch,
      endMs: end.millisecondsSinceEpoch,
    );
  }

  bool _matchesFilters(
    PurchaseWithDetails item,
    ({int startMs, int endMs})? bounds,
  ) {
    final status = _statusFilter;
    if (status != null && item.purchase.status != status) return false;
    if (bounds != null) {
      final ms = item.purchase.purchaseDate;
      if (ms < bounds.startMs || ms >= bounds.endMs) return false;
    }
    final query = _searchQuery.trim().toLowerCase();
    if (query.isNotEmpty) {
      final notes = item.purchase.notes;
      final hit =
          item.purchase.purchaseNumber.toLowerCase().contains(query) ||
          item.supplier.name.toLowerCase().contains(query) ||
          (notes != null && notes.toLowerCase().contains(query));
      if (!hit) return false;
    }
    return true;
  }

  /// The four KPI cards, counted over the UNFILTERED snapshot:
  /// Total = every PO; Pending Receipts = ordered + partially
  /// received (stock still owed); Received = received; Cancelled =
  /// cancelled + partially received & cancelled. Drafts count only
  /// in Total — a draft is not yet an order awaiting receipt.
  Widget _buildKpiRow(
    AppLocalizations loc,
    List<PurchaseWithDetails> purchases,
  ) {
    var pending = 0;
    var received = 0;
    var cancelled = 0;
    for (final entry in purchases) {
      switch (entry.purchase.status) {
        case PurchaseStatus.ordered:
        case PurchaseStatus.partiallyReceived:
          pending++;
        case PurchaseStatus.received:
          received++;
        case PurchaseStatus.cancelled:
        case PurchaseStatus.partiallyReceivedAndCancelled:
          cancelled++;
        case PurchaseStatus.draft:
          break;
      }
    }
    final cards = <Widget>[
      _PurchaseKpiCard(
        icon: Icons.receipt_long_outlined,
        background: AppColors.kpiGreen,
        iconColor: AppColors.tileGreenIcon,
        label: loc.t('totalPurchaseOrders'),
        value: '${purchases.length}',
      ),
      _PurchaseKpiCard(
        icon: Icons.local_shipping_outlined,
        background: AppColors.kpiYellow,
        iconColor: AppColors.tileYellowIcon,
        label: loc.t('pendingReceipts'),
        value: '$pending',
      ),
      _PurchaseKpiCard(
        icon: Icons.inventory_2_outlined,
        background: AppColors.kpiBlue,
        iconColor: AppColors.tileBlueIcon,
        label: loc.t('receivedOrders'),
        value: '$received',
      ),
      _PurchaseKpiCard(
        icon: Icons.cancel_outlined,
        background: AppColors.kpiPurple,
        iconColor: AppColors.tilePurpleIcon,
        label: loc.t('cancelledOrders'),
        value: '$cancelled',
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 1100) {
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
        }
        // Compact: 2 x 2 (C-5.3 pattern).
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
      },
    );
  }

  /// A white rounded selector shell with a small muted label above
  /// the dropdown value, as in the C-5.5 reference toolbar.
  Widget _buildFilterSelector({required String label, required Widget child}) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
          child,
        ],
      ),
    );
  }

  Widget _buildToolbar(AppLocalizations loc) {
    const dropdownStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      color: AppColors.textPrimary,
    );
    final searchField = TextField(
      controller: _searchCtrl,
      onChanged: (value) => setState(() => _searchQuery = value),
      decoration: InputDecoration(
        hintText: loc.t('purchasesSearchHint'),
        prefixIcon: const Icon(Icons.search),
        filled: true,
        fillColor: AppColors.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.primary, width: 2),
        ),
      ),
    );
    final dateSelector = _buildFilterSelector(
      label: loc.t('dateRange'),
      child: DropdownButton<_PoDateRange>(
        value: _dateRange,
        isExpanded: true,
        isDense: true,
        style: dropdownStyle,
        underline: const SizedBox.shrink(),
        items: [
          DropdownMenuItem(
            value: _PoDateRange.all,
            child: Text(loc.t('allDates'), overflow: TextOverflow.ellipsis),
          ),
          DropdownMenuItem(
            value: _PoDateRange.today,
            child: Text(loc.t('today'), overflow: TextOverflow.ellipsis),
          ),
          DropdownMenuItem(
            value: _PoDateRange.last7Days,
            child: Text(loc.t('last7Days'), overflow: TextOverflow.ellipsis),
          ),
          DropdownMenuItem(
            value: _PoDateRange.last30Days,
            child: Text(loc.t('last30Days'), overflow: TextOverflow.ellipsis),
          ),
          DropdownMenuItem(
            value: _PoDateRange.thisMonth,
            child: Text(loc.t('thisMonth'), overflow: TextOverflow.ellipsis),
          ),
        ],
        onChanged: (value) {
          if (value != null) setState(() => _dateRange = value);
        },
      ),
    );
    final statusSelector = _buildFilterSelector(
      label: loc.t('status'),
      child: DropdownButton<PurchaseStatus?>(
        value: _statusFilter,
        isExpanded: true,
        isDense: true,
        style: dropdownStyle,
        underline: const SizedBox.shrink(),
        items: [
          DropdownMenuItem<PurchaseStatus?>(
            value: null,
            child: Text(loc.t('allStatus'), overflow: TextOverflow.ellipsis),
          ),
          for (final status in PurchaseStatus.values)
            DropdownMenuItem<PurchaseStatus?>(
              value: status,
              child: Text(
                loc.t(status.localizationKey),
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: (value) => setState(() => _statusFilter = value),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 1100) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: searchField),
              const SizedBox(width: 12),
              SizedBox(width: 210, child: dateSelector),
              const SizedBox(width: 12),
              SizedBox(width: 210, child: statusSelector),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            searchField,
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: dateSelector),
                const SizedBox(width: 12),
                Expanded(child: statusSelector),
              ],
            ),
          ],
        );
      },
    );
  }

  /// Phone-width purchase-order card. The desktop table squeezed
  /// six columns into 360 dp and hid receiving behind an unlabelled
  /// icon at the far right — a user who created a PO could not find
  /// how to receive it. The card stacks PO number + status badge,
  /// supplier/date/total, the ordered items, and clearly labelled
  /// Receive / Cancel buttons.
  Widget _mobilePoCard(
    BuildContext context, {
    required PurchaseWithDetails item,
    required AppLocalizations loc,
    required bool canReceive,
    required bool canCancel,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  item.purchase.purchaseNumber,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              purchaseStatusBadge(item.purchase.status, loc),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            item.supplier.name,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          Text(
            '${AppFormatters.date(msToDateTime(item.purchase.purchaseDate))}'
            ' · ${AppFormatters.currency(ScaledValueConverter.storageToMoney(item.purchase.totalAmount))}',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
          ),
          if (item.items.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final entry in item.items)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '${entry.medicine.name} — ${loc.t('orderedQty')}: '
                  '${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(entry.item.orderedQuantity))}',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                  ),
                ),
              ),
          ],
          if (canReceive || canCancel) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                if (canReceive)
                  Expanded(
                    flex: 3,
                    child: Tooltip(
                      message: loc.t('receiveGoods'),
                      child: ElevatedButton.icon(
                        icon: const Icon(Icons.inventory_outlined),
                        label: Text(
                          loc.t('receiveGoods'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: () =>
                            _showReceiveGoodsDialog(context, ref, item),
                      ),
                    ),
                  ),
                if (canReceive && canCancel) const SizedBox(width: 8),
                if (canCancel)
                  Expanded(
                    flex: 2,
                    child: Tooltip(
                      message: loc.t('cancelPurchaseOrder'),
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.cancel_outlined),
                        label: Text(
                          loc.t('cancel'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.error,
                          side: const BorderSide(color: AppColors.error),
                        ),
                        onPressed: () =>
                            _cancelPurchaseOrder(context, ref, item),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);
    final pharmacyId = authState.currentPharmacy?.id ?? '';
    final supplierDao = ref.watch(supplierDaoProvider);
    final medicineDao = ref.watch(medicineDaoProvider);
    // Role drives Cancel-button visibility only (Admin-only action);
    // PurchaseService enforces the same rule server-side.
    final currentRole = ref.watch(currentUserRoleProvider).valueOrNull;
    final loc = AppLocalizations.of(context);
    final compact = AppBreakpoints.isCompactWidth(
      MediaQuery.sizeOf(context).width,
    );
    final phone = MediaQuery.sizeOf(context).width < AppBreakpoints.mobile;

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: Padding(
        padding: EdgeInsets.all(compact ? 16 : 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header Row
            StreamBuilder<List<Supplier>>(
              stream: supplierDao.watchAll(pharmacyId),
              builder: (context, supSnap) {
                final suppliers = supSnap.data ?? [];
                return StreamBuilder<List<MedicineWithCategory>>(
                  stream: medicineDao.watchAll(pharmacyId),
                  builder: (context, medSnap) {
                    final medicines = medSnap.data ?? [];

                    // C-10: the tile, the title and the two
                    // action buttons cannot share one row at phone
                    // widths (their fixed widths alone exceed
                    // 360 px), so below 700 px available the
                    // buttons wrap underneath the title. At 700 px
                    // and above the original single row is kept,
                    // unchanged.
                    final headerTitle = Row(
                      children: [
                        // C-5.5: emerald icon tile, matching the
                        // other redesigned module headers.
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.shopping_bag_outlined,
                            color: Colors.white,
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 14),
                        // Phase E8 (finding F-12): title block
                        // flexes + ellipsizes (same header fix as
                        // the other list pages).
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                loc.t('purchases'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                loc.t('purchasesSubtitle'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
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
                        icon: const Icon(Icons.business_outlined),
                        label: Text(loc.t('distributors')),
                        style: OutlinedButton.styleFrom(
                          backgroundColor: AppColors.surface,
                        ),
                        onPressed: () =>
                            _showManageSuppliersDialog(context, ref),
                      ),
                      ElevatedButton.icon(
                        icon: const Icon(Icons.add),
                        label: Text(loc.t('newPO')),
                        onPressed: () => _showCreatePoDialog(
                          context,
                          ref,
                          suppliers,
                          medicines,
                        ),
                      ),
                    ];
                    return LayoutBuilder(
                      builder: (context, constraints) {
                        if (constraints.maxWidth >= 700) {
                          return Row(
                            children: [
                              Expanded(child: headerTitle),
                              const SizedBox(width: 12),
                              Row(
                                children: [
                                  headerActions[0],
                                  const SizedBox(width: 12),
                                  headerActions[1],
                                ],
                              ),
                            ],
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            headerTitle,
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 12,
                              runSpacing: 8,
                              children: headerActions,
                            ),
                          ],
                        );
                      },
                    );
                  },
                );
              },
            ),
            const SizedBox(height: 20),

            // Purchases section (C-5.5): the PO stream now wraps the
            // KPI row and the filter toolbar as well as the table —
            // all three read the same snapshot, so the loading spinner
            // and the E4 error state cover the whole section.
            Expanded(
              child: StreamBuilder<List<PurchaseWithDetails>>(
                stream: _poStreamFor(pharmacyId),
                builder: (context, snapshot) {
                  // Phase E4 (finding F-2): error state with Retry
                  // instead of a spinner that never ends.
                  if (snapshot.hasError) {
                    return LoadErrorState(onRetry: _reloadPoList);
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }

                  final purchases = snapshot.data!;
                  final bounds = _dateRangeBounds();
                  final filtered = purchases
                      .where((entry) => _matchesFilters(entry, bounds))
                      .toList();

                  final tableCard = Card(
                    child: purchases.isEmpty
                        ? Center(child: Text(loc.t('noPurchases')))
                        : filtered.isEmpty
                        ? Center(child: Text(loc.t('noData')))
                        : ListView.separated(
                            itemCount: filtered.length + 1,
                            separatorBuilder: (context, index) =>
                                const Divider(height: 1),
                            itemBuilder: (context, index) {
                              if (index == 0) {
                                // Phone widths use stacked PO cards
                                // (below), not the desktop table.
                                if (phone) return const SizedBox.shrink();
                                return Container(
                                  color: AppColors.background,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 12,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        flex: 3,
                                        child: Text(
                                          loc.t('poNumber'),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 3,
                                        child: Text(
                                          loc.t('supplier'),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 2,
                                        child: Text(
                                          loc.t('date'),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 2,
                                        child: Text(
                                          loc.t('estTotal'),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 2,
                                        child: Text(
                                          loc.t('status'),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 2,
                                        child: Text(
                                          loc.t('action'),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }

                              final item = filtered[index - 1];
                              final canReceive =
                                  item.purchase.status ==
                                      PurchaseStatus.ordered ||
                                  item.purchase.status ==
                                      PurchaseStatus.partiallyReceived;
                              final canCancel =
                                  currentRole == RoleName.admin &&
                                  (item.purchase.status ==
                                          PurchaseStatus.draft ||
                                      item.purchase.status ==
                                          PurchaseStatus.ordered ||
                                      item.purchase.status ==
                                          PurchaseStatus.partiallyReceived);

                              if (phone) {
                                return _mobilePoCard(
                                  context,
                                  item: item,
                                  loc: loc,
                                  canReceive: canReceive,
                                  canCancel: canCancel,
                                );
                              }
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 14,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      flex: 3,
                                      child: Text(
                                        item.purchase.purchaseNumber,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 3,
                                      child: Text(item.supplier.name),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Text(
                                        AppFormatters.date(
                                          msToDateTime(
                                            item.purchase.purchaseDate,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Text(
                                        AppFormatters.currency(
                                          ScaledValueConverter.storageToMoney(
                                            item.purchase.totalAmount,
                                          ),
                                        ),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Align(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: purchaseStatusBadge(
                                          item.purchase.status,
                                          loc,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: canReceive || canCancel
                                          ? Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                if (canReceive)
                                                  IconButton(
                                                    icon: const Icon(
                                                      Icons.inventory_outlined,
                                                    ),
                                                    tooltip: loc.t(
                                                      'receiveGoods',
                                                    ),
                                                    onPressed: () =>
                                                        _showReceiveGoodsDialog(
                                                          context,
                                                          ref,
                                                          item,
                                                        ),
                                                  ),
                                                if (canCancel)
                                                  IconButton(
                                                    icon: const Icon(
                                                      Icons.cancel_outlined,
                                                    ),
                                                    tooltip: loc.t(
                                                      'cancelPurchaseOrder',
                                                    ),
                                                    style: IconButton.styleFrom(
                                                      foregroundColor:
                                                          AppColors.error,
                                                    ),
                                                    onPressed: () =>
                                                        _cancelPurchaseOrder(
                                                          context,
                                                          ref,
                                                          item,
                                                        ),
                                                  ),
                                              ],
                                            )
                                          : const Text('-'),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  );

                  // Short viewports (e.g. 760x540, or 900x600 at 130%
                  // text scale): the KPI row + toolbar would squeeze
                  // the table into a sliver too short to build its
                  // first data row. Below 640 px of section height
                  // the whole section scrolls instead, and the table
                  // keeps a usable fixed height.
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      if (constraints.maxHeight < 640) {
                        return SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildKpiRow(loc, purchases),
                              const SizedBox(height: 16),
                              _buildToolbar(loc),
                              const SizedBox(height: 16),
                              SizedBox(
                                height: phone ? 480 : 320,
                                child: tableCard,
                              ),
                            ],
                          ),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildKpiRow(loc, purchases),
                          const SizedBox(height: 16),
                          _buildToolbar(loc),
                          const SizedBox(height: 16),
                          Expanded(child: tableCard),
                        ],
                      );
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
}

/// C-5.5 toolbar date-range presets (client-side filter only).
enum _PoDateRange { all, today, last7Days, last30Days, thisMonth }

/// C-5.5 pastel KPI card (page-local, following the C-5.3 summary
/// card pattern): a white icon tile on a pastel background, a muted
/// label, and a large count. Counts only — no comparison or trend
/// line is ever shown, because no honest historical baseline exists
/// on this page.
class _PurchaseKpiCard extends StatelessWidget {
  final IconData icon;
  final Color background;
  final Color iconColor;
  final String label;
  final String value;

  const _PurchaseKpiCard({
    required this.icon,
    required this.background,
    required this.iconColor,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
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
        padding: EdgeInsets.all(phone ? 12 : 14),
        child: Row(
          children: [
            Container(
              width: phone ? 36 : 40,
              height: phone ? 36 : 40,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: phone ? 18 : 20, color: iconColor),
            ),
            SizedBox(width: phone ? 8 : 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    maxLines: phone ? 3 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: phone ? 12 : 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      value,
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textPrimary,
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

class _ReceiveRowData {
  final PurchaseItemWithMedicine purchaseItem;
  final TextEditingController batchCtrl;
  DateTime expiryDate;
  final TextEditingController qtyCtrl;
  final TextEditingController costCtrl;

  _ReceiveRowData({
    required this.purchaseItem,
    required this.batchCtrl,
    required this.expiryDate,
    required this.qtyCtrl,
    required this.costCtrl,
  });
}
