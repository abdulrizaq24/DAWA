import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/pharmacy_time.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../../data/daos/inventory_dao.dart';
import '../../data/daos/medicine_dao.dart';
import '../../data/database/database.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/authorization_service.dart';
import '../../app/theme.dart';
import '../shared/adjust_stock_dialog.dart';
import '../shared/error_messages.dart';
import '../shared/load_error_state.dart';
import '../shared/responsive.dart';
import '../shared/status_badge.dart';
import '../shared/status_presentation.dart';

/// The Inventory page's tabs, in display order. Dashboard stat cards
/// deep-link to a tab through the `/inventory?tab=...` query parameter
/// (Phase E3, findings C-2/C-9); [fromQuery] maps the parameter value,
/// with anything unknown or absent opening [batches].
enum InventoryTab {
  batches,
  expiring,
  expired,
  lowStock,
  audit;

  static InventoryTab fromQuery(String? value) {
    return switch (value) {
      'expiring' => InventoryTab.expiring,
      'expired' => InventoryTab.expired,
      'lowstock' => InventoryTab.lowStock,
      'audit' => InventoryTab.audit,
      _ => InventoryTab.batches,
    };
  }
}

class InventoryPage extends ConsumerStatefulWidget {
  const InventoryPage({super.key, this.initialTab = InventoryTab.batches});

  /// The tab shown first; also re-applied when a deep link targets a
  /// different tab while the page is already mounted.
  final InventoryTab initialTab;

  @override
  ConsumerState<InventoryPage> createState() => _InventoryPageState();
}

class _InventoryPageState extends ConsumerState<InventoryPage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  // Phase E4 (findings C-12 / F-6): every list on this page is
  // backed by a STORED future/stream, created once per pharmacy and
  // reused across rebuilds. Previously the tab futures were created
  // inside build() (refired on every rebuild) and tab 1 created one
  // future PER ROW. [_reloadAll] drops them all so a Retry — or a
  // completed stock adjustment — re-queries everything exactly once.
  Stream<List<MedicineWithCategory>>? _medicinesStream;
  String? _medicinesPharmacyId;
  Future<Map<String, List<Batche>>>? _batchesByMedicine;
  String? _batchesPharmacyId;
  Future<List<dynamic>>? _expiringFuture;
  String? _expiringPharmacyId;
  Future<List<dynamic>>? _expiredFuture;
  String? _expiredPharmacyId;
  Future<List<LowStockMedicine>>? _lowStockFuture;
  String? _lowStockPharmacyId;
  Future<List<InventoryTransactionWithDetails>>? _auditFuture;
  String? _auditPharmacyId;

  Stream<List<MedicineWithCategory>> _medicinesStreamFor(String pharmacyId) {
    if (_medicinesStream == null || _medicinesPharmacyId != pharmacyId) {
      _medicinesPharmacyId = pharmacyId;
      _medicinesStream = ref.read(medicineDaoProvider).watchAll(pharmacyId);
    }
    return _medicinesStream!;
  }

  /// All batches of the pharmacy, grouped by medicine — tab 1's
  /// single page-level load (finding C-12).
  Future<Map<String, List<Batche>>> _batchesFutureFor(String pharmacyId) {
    if (_batchesByMedicine == null || _batchesPharmacyId != pharmacyId) {
      _batchesPharmacyId = pharmacyId;
      _batchesByMedicine = ref
          .read(batchDaoProvider)
          .getAllBatches(pharmacyId)
          .then((batches) {
            final grouped = <String, List<Batche>>{};
            for (final b in batches) {
              grouped.putIfAbsent(b.medicineId, () => []).add(b);
            }
            return grouped;
          });
    }
    return _batchesByMedicine!;
  }

  Future<List<dynamic>> _expiringFutureFor(String pharmacyId) {
    if (_expiringFuture == null || _expiringPharmacyId != pharmacyId) {
      _expiringPharmacyId = pharmacyId;
      _expiringFuture = Future.wait<dynamic>([
        ref
            .read(inventoryServiceProvider)
            .getExpiringBatches(
              pharmacyId,
              daysThreshold: expiringSoonThresholdDays,
            ),
        // activeOnly: false — a batch of a since-deactivated medicine
        // must still resolve to its name here.
        ref.read(medicineDaoProvider).getAll(pharmacyId, activeOnly: false),
      ]);
    }
    return _expiringFuture!;
  }

  Future<List<dynamic>> _expiredFutureFor(String pharmacyId) {
    if (_expiredFuture == null || _expiredPharmacyId != pharmacyId) {
      _expiredPharmacyId = pharmacyId;
      _expiredFuture = Future.wait<dynamic>([
        ref.read(inventoryServiceProvider).getExpiredBatches(pharmacyId),
        ref.read(medicineDaoProvider).getAll(pharmacyId, activeOnly: false),
      ]);
    }
    return _expiredFuture!;
  }

  Future<List<LowStockMedicine>> _lowStockFutureFor(String pharmacyId) {
    if (_lowStockFuture == null || _lowStockPharmacyId != pharmacyId) {
      _lowStockPharmacyId = pharmacyId;
      _lowStockFuture = ref
          .read(inventoryServiceProvider)
          .getLowStockMedicines(pharmacyId);
    }
    return _lowStockFuture!;
  }

  Future<List<InventoryTransactionWithDetails>> _auditFutureFor(
    String pharmacyId,
  ) {
    if (_auditFuture == null || _auditPharmacyId != pharmacyId) {
      _auditPharmacyId = pharmacyId;
      _auditFuture = ref.read(inventoryDaoProvider).getTransactions(pharmacyId);
    }
    return _auditFuture!;
  }

  void _reloadAll() {
    setState(() {
      _medicinesStream = null;
      _batchesByMedicine = null;
      _expiringFuture = null;
      _expiredFuture = null;
      _lowStockFuture = null;
      _auditFuture = null;
    });
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: InventoryTab.values.length,
      initialIndex: widget.initialTab.index,
      vsync: this,
    );
    // Rebuilds the phone tab selector (below) on tab changes,
    // including swipes in the TabBarView.
    _tabController.addListener(_onTabChanged);
  }

  @override
  void didUpdateWidget(InventoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab) {
      _tabController.animateTo(widget.initialTab.index);
    }
  }

  /// Batches-tab search (Phase E8, finding F-13): a client-side
  /// filter over the catalogue stream this page already loads — no
  /// new queries. The text lives in a controller so the field keeps
  /// focus while the list below it rebuilds.
  final _batchSearchController = TextEditingController();

  void _onTabChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _batchSearchController.dispose();
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  /// Feature B: correct a batch's stored expiry date. Modelled on
  /// [showAdjustStockDialog]: the current value is shown as
  /// read-only context, the new date is a text field holding the
  /// canonical `yyyy-MM-dd` string (with a date-picker affordance),
  /// and a correction reason is mandatory. Only the expiry date is
  /// editable here — quantity and price corrections stay with their
  /// own flows. The service enforces authorization and writes the
  /// audit row atomically; on success the page reloads through
  /// [_reloadAll] so every tab, badge, and downstream view re-derives
  /// its classification from the corrected string.
  void _showEditBatchExpiryDialog(
    BuildContext context,
    MedicineWithCategory medicine,
    Batche batch,
  ) {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final dateCtrl = TextEditingController(text: batch.expiryDate);
    final reasonCtrl = TextEditingController();

    bool isStrictExpiryDate(String text) {
      if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) return false;
      try {
        return dateToExpiryString(DateTime.parse(text)) == text;
      } on Object {
        return false;
      }
    }

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          '${loc.t('expiryCorrectionTitle')}: ${medicine.medicine.name}',
        ),
        content: SizedBox(
          width: clampedDialogWidth(ctx, 440),
          child: Form(
            key: formKey,
            // Phase E8 (finding F-5): scrollable dialog body, actions
            // stay pinned by the AlertDialog scaffold.
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${loc.t('batchNumber')}: ${batch.batchNumber}'),
                  Text(
                    '${loc.t('currentExpiry')}: '
                    '${AppFormatters.dateCalendar(expiryStringToDate(batch.expiryDate))}',
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    key: const Key('expiryCorrectionDateField'),
                    controller: dateCtrl,
                    keyboardType: TextInputType.datetime,
                    decoration: InputDecoration(
                      labelText: '${loc.t('newExpiry')} *',
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.calendar_today_outlined),
                        onPressed: () async {
                          final text = dateCtrl.text.trim();
                          var initial = expiryStringToDate(batch.expiryDate);
                          if (isStrictExpiryDate(text)) {
                            initial = expiryStringToDate(text);
                          }
                          // Corrections may legitimately move a
                          // date into the past (an already-expired
                          // batch), so the picker range is wide in
                          // both directions.
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: initial,
                            firstDate: DateTime(2000),
                            lastDate: DateTime(2100),
                          );
                          if (picked != null) {
                            dateCtrl.text = dateToExpiryString(picked);
                          }
                        },
                      ),
                    ),
                    validator: (v) => v == null || !isStrictExpiryDate(v.trim())
                        ? loc.t('expiryDateInvalid')
                        : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('expiryCorrectionReasonField'),
                    controller: reasonCtrl,
                    decoration: InputDecoration(
                      labelText: '${loc.t('expiryCorrectionReason')} *',
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? loc.t('expiryCorrectionReasonRequired')
                        : null,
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
              final newExpiry = dateCtrl.text.trim();
              if (newExpiry == batch.expiryDate) {
                // A no-op edit is not a correction: the service
                // rejects it too, but saying so here keeps the
                // dialog open with a specific message.
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(loc.t('expiryUnchanged'))),
                );
                return;
              }
              final authState = ref.read(authStateProvider);
              final pharmacyId = authState.currentPharmacy?.id ?? '';
              final userId = authState.currentUser?.id ?? '';

              final inventoryService = ref.read(inventoryServiceProvider);
              try {
                await inventoryService.correctBatchExpiryDate(
                  pharmacyId: pharmacyId,
                  batchId: batch.id,
                  newExpiryDate: newExpiry,
                  reason: reasonCtrl.text.trim(),
                  userId: userId,
                );
                if (context.mounted) Navigator.pop(ctx);
                // Refresh every stored load (Phase E4 pattern): the
                // Expired/Expiring tabs, badges, and totals must
                // reflect the corrected date without leaving the
                // page.
                _reloadAll();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(loc.t('expiryCorrected'))),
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
            },
            child: Text(loc.t('saveCorrection')),
          ),
        ],
      ),
    );
  }

  /// Pastel medicine-tile palette (C-5.2 tile pairs), cycled
  /// deterministically by medicine id so a medicine keeps the same
  /// tile colour on every load (the C-5.7 avatar pattern).
  static const List<(Color, Color)> _medicineTilePalette = [
    (AppColors.tileGreen, AppColors.tileGreenIcon),
    (AppColors.tileYellow, AppColors.tileYellowIcon),
    (AppColors.tileBlue, AppColors.tileBlueIcon),
    (AppColors.tilePurple, AppColors.tilePurpleIcon),
    (AppColors.tilePink, AppColors.tilePinkIcon),
  ];

  /// The leading pastel icon tile on tab 1's medicine rows
  /// (C-5.8 visual redesign — presentation only).
  Widget _medicineTile(String medicineId) {
    final hash = medicineId.codeUnits.fold<int>(0, (sum, unit) => sum + unit);
    final (background, foreground) =
        _medicineTilePalette[hash % _medicineTilePalette.length];
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(Icons.medication_outlined, color: foreground, size: 22),
    );
  }

  /// One tab of the inventory TabBar: icon + label in a row
  /// (C-5.8 visual redesign — the label text is the same localized
  /// string the plain Tab rendered before).
  Tab _iconTab(IconData icon, String label) {
    return Tab(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 6),
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }

  /// Phone-width tab selector: all five tabs visible at once as
  /// labelled chips wrapping to a second line — the scrollable
  /// TabBar hid the last tabs off-screen at 360dp (user rule:
  /// everything visible, nothing behind horizontal scroll).
  /// Same controller, destinations, order and labels.
  Widget _mobileTabSelector(AppLocalizations loc) {
    final tabs = <(IconData, String)>[
      (Icons.layers_outlined, loc.t('tabBatches')),
      (
        Icons.calendar_month_outlined,
        loc
            .t('expiringSoonLabel')
            .replaceAll('{days}', '$expiringSoonThresholdDays'),
      ),
      (Icons.timer_off_outlined, loc.t('tabExpired')),
      (Icons.warning_amber_outlined, loc.t('tabLowStock')),
      (Icons.show_chart, loc.t('tabAudit')),
    ];
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (var i = 0; i < tabs.length; i++)
            ChoiceChip(
              avatar: Icon(tabs[i].$1, size: 16),
              label: Text(tabs[i].$2),
              selected: _tabController.index == i,
              onSelected: (_) => _tabController.animateTo(i),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);
    final pharmacyId = authState.currentPharmacy?.id ?? '';
    final loc = AppLocalizations.of(context);
    // Feature B: the batch-expiry correction action is rendered
    // only for actors holding the (Admin-only) permission — a
    // convenience mirror of the service-layer enforcement in
    // InventoryService.correctBatchExpiryDate, which rejects
    // unauthorized actors regardless of what the UI shows.
    final currentRole = ref.watch(currentUserRoleProvider).valueOrNull;
    final canCorrectExpiry =
        currentRole != null &&
        AuthorizationService.roleCan(
          currentRole,
          Permission.correctBatchExpiry,
        );

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: Padding(
        // Phone widths reclaim 16dp of content width (the other
        // list pages already use 16dp compact padding).
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // C-5.8: header with the emerald icon tile used by the
            // other redesigned modules; the title/subtitle texts and
            // their localization keys are unchanged.
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.inventory_2_outlined,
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
                        loc.t('inventory'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        loc.t('inventorySubtitle'),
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
            ),
            const SizedBox(height: 20),

            // C-5.8: tabs gain icons and the C-5.4 tab styling; the
            // controller, scrollability, destinations, order and
            // label strings are unchanged.
            if (MediaQuery.sizeOf(context).width < 600)
              _mobileTabSelector(loc)
            else
              TabBar(
                controller: _tabController,
                isScrollable: true,
                // C-10: pin the scrollable bar to the start edge so
                // the five icon+label tabs scroll from the leading
                // side at phone widths (Arabic labels included).
                tabAlignment: TabAlignment.start,
                labelColor: AppColors.primary,
                unselectedLabelColor: AppColors.textMuted,
                indicatorColor: AppColors.primary,
                labelStyle: const TextStyle(fontWeight: FontWeight.w700),
                unselectedLabelStyle: const TextStyle(
                  fontWeight: FontWeight.w500,
                ),
                indicatorWeight: 3,
                indicatorSize: TabBarIndicatorSize.label,
                dividerColor: AppColors.border,
                tabs: [
                  _iconTab(Icons.layers_outlined, loc.t('tabBatches')),
                  _iconTab(
                    Icons.calendar_month_outlined,
                    loc
                        .t('expiringSoonLabel')
                        .replaceAll('{days}', '$expiringSoonThresholdDays'),
                  ),
                  _iconTab(Icons.timer_off_outlined, loc.t('tabExpired')),
                  _iconTab(Icons.warning_amber_outlined, loc.t('tabLowStock')),
                  _iconTab(Icons.show_chart, loc.t('tabAudit')),
                ],
              ),
            const SizedBox(height: 16),

            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  // Tab 1: Batch & Stock List
                  Card(
                    child: Column(
                      children: [
                        // Phase E8 (finding F-13): search filters
                        // the batch list by medicine name, over the
                        // data this page already loads. Per-medicine
                        // stock figures in each row are unaffected —
                        // the filter only chooses which medicines
                        // are listed.
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                          child: TextField(
                            key: const Key('inventoryBatchSearch'),
                            controller: _batchSearchController,
                            decoration: InputDecoration(
                              hintText: loc.t('searchInventoryHint'),
                              // C-5.8: the reference's white rounded
                              // search bar (the theme already fills
                              // fields white; the radius/border are
                              // pinned here to match the reference).
                              filled: true,
                              fillColor: AppColors.surface,
                              border: const OutlineInputBorder(
                                borderRadius: BorderRadius.all(
                                  Radius.circular(12),
                                ),
                                borderSide: BorderSide(color: AppColors.border),
                              ),
                              enabledBorder: const OutlineInputBorder(
                                borderRadius: BorderRadius.all(
                                  Radius.circular(12),
                                ),
                                borderSide: BorderSide(color: AppColors.border),
                              ),
                              focusedBorder: const OutlineInputBorder(
                                borderRadius: BorderRadius.all(
                                  Radius.circular(12),
                                ),
                                borderSide: BorderSide(
                                  color: AppColors.primary,
                                  width: 2,
                                ),
                              ),
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: _batchSearchController.text.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.clear),
                                      tooltip: loc.t('clear'),
                                      onPressed: () {
                                        _batchSearchController.clear();
                                        setState(() {});
                                      },
                                    )
                                  : null,
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        Expanded(
                          child: StreamBuilder<List<MedicineWithCategory>>(
                            stream: _medicinesStreamFor(pharmacyId),
                            builder: (context, medSnap) {
                              // Phase E4 (finding F-2): a stream error is
                              // an error state, not an endless spinner.
                              if (medSnap.hasError) {
                                return LoadErrorState(onRetry: _reloadAll);
                              }
                              if (!medSnap.hasData) {
                                return const Center(
                                  child: CircularProgressIndicator(),
                                );
                              }

                              final medicines = medSnap.data!;
                              if (medicines.isEmpty) {
                                return Center(child: Text(loc.t('noData')));
                              }

                              // Phase E4 (finding C-12): ONE page-level
                              // batches load — every batch of the pharmacy,
                              // grouped by medicine in memory — replaces
                              // the per-row getBatchesForMedicine futures.
                              // A rebuild refires nothing, and a row can
                              // never render 'Total Stock: 0' while its
                              // data is in flight or has failed.
                              return FutureBuilder<Map<String, List<Batche>>>(
                                future: _batchesFutureFor(pharmacyId),
                                builder: (context, batchSnap) {
                                  if (batchSnap.hasError) {
                                    return LoadErrorState(onRetry: _reloadAll);
                                  }
                                  final batchesByMedicine = batchSnap.data;

                                  // Phase E8 (finding F-13): the search
                                  // query filters which medicines are
                                  // listed; every figure inside a row is
                                  // computed from the same unfiltered batch
                                  // data as before.
                                  final query = _batchSearchController.text
                                      .trim()
                                      .toLowerCase();
                                  final visibleMedicines = query.isEmpty
                                      ? medicines
                                      : medicines
                                            .where(
                                              (m) => m.medicine.name
                                                  .toLowerCase()
                                                  .contains(query),
                                            )
                                            .toList();
                                  if (batchesByMedicine != null &&
                                      visibleMedicines.isEmpty) {
                                    return Center(
                                      child: Text(loc.t('noMedicinesFound')),
                                    );
                                  }

                                  return ListView.separated(
                                    itemCount: visibleMedicines.length,
                                    separatorBuilder: (context, index) =>
                                        const Divider(height: 1),
                                    itemBuilder: (context, index) {
                                      final med = visibleMedicines[index];

                                      if (batchesByMedicine == null) {
                                        // Still loading: header only — any
                                        // totals shown now would be fiction
                                        // (finding C-12).
                                        return ListTile(
                                          leading: _medicineTile(
                                            med.medicine.id,
                                          ),
                                          title: Text(
                                            med.medicine.name,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          subtitle: const Text('…'),
                                        );
                                      }

                                      final batches =
                                          batchesByMedicine[med.medicine.id] ??
                                          const <Batche>[];
                                      // Split the physical total into usable
                                      // vs expired on the pharmacy calendar
                                      // (Phase E3, finding C-3), from the
                                      // batch list already fetched here: a
                                      // batch counts as usable while its
                                      // expiry date is pharmacy-today or
                                      // later — the exact predicate FEFO and
                                      // the POS available-stock figure use —
                                      // so expired quantities are never
                                      // presented as sellable stock.
                                      final pharmacyToday =
                                          PharmacyTime.todayExpiryString();
                                      var totalStock = 0.0;
                                      var usableStock = 0.0;
                                      var expiredStock = 0.0;
                                      for (final b in batches) {
                                        final qty =
                                            ScaledValueConverter.storageToQuantity(
                                              b.currentQuantity,
                                            );
                                        totalStock += qty;
                                        if (b.expiryDate.compareTo(
                                              pharmacyToday,
                                            ) >=
                                            0) {
                                          usableStock += qty;
                                        } else {
                                          expiredStock += qty;
                                        }
                                      }
                                      final unit = med.medicine.baseUnit;
                                      var subtitleText =
                                          '${loc.t('usableStock')}: ${AppFormatters.quantity(usableStock)} $unit'
                                          ' | ${loc.t('stockTotal')}: ${AppFormatters.quantity(totalStock)} $unit'
                                          ' | ${loc.t('reorderLevel')}: ${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(med.medicine.reorderLevel))}';
                                      if (expiredStock > 0) {
                                        subtitleText +=
                                            ' | ${loc.t('expiredStock')}: ${AppFormatters.quantity(expiredStock)} $unit';
                                      }

                                      return ExpansionTile(
                                        // C-5.8: pastel leading tile, the
                                        // reference's mint wash on the
                                        // expanded row, and no divider
                                        // borders of its own (the list's
                                        // separators stay the only
                                        // dividers).
                                        leading: _medicineTile(med.medicine.id),
                                        backgroundColor: AppColors.lightEmerald,
                                        collapsedBackgroundColor:
                                            Colors.transparent,
                                        shape: const Border(),
                                        collapsedShape: const Border(),
                                        title: Text(
                                          med.medicine.name,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        subtitle: Text(subtitleText),
                                        children: batches.isEmpty
                                            ? [
                                                Padding(
                                                  padding: const EdgeInsets.all(
                                                    12,
                                                  ),
                                                  child: Text(
                                                    loc.t('noBatches'),
                                                  ),
                                                ),
                                              ]
                                            : batches.map((b) {
                                                if (MediaQuery.sizeOf(
                                                      context,
                                                    ).width <
                                                    600) {
                                                  return Padding(
                                                    padding:
                                                        const EdgeInsetsDirectional.fromSTEB(
                                                          32,
                                                          8,
                                                          8,
                                                          8,
                                                        ),
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          '${loc.t('batchNumber')}: ${b.batchNumber}',
                                                        ),
                                                        Text(
                                                          '${loc.t('expiry')}: ${AppFormatters.dateCalendar(expiryStringToDate(b.expiryDate))} | ${loc.t('purchasePrice')}: ${AppFormatters.currency(ScaledValueConverter.storageToMoney(b.purchasePrice))}',
                                                          style: const TextStyle(
                                                            color: AppColors
                                                                .textSecondary,
                                                            fontSize: 12,
                                                          ),
                                                        ),
                                                        Row(
                                                          children: [
                                                            batchExpiryBadge(
                                                              b.expiryDate,
                                                              loc,
                                                            ),
                                                            const SizedBox(
                                                              width: 8,
                                                            ),
                                                            Expanded(
                                                              child: Text(
                                                                '${loc.t('stock')}: ${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(b.currentQuantity))}',
                                                                maxLines: 1,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style: const TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                        const SizedBox(
                                                          height: 8,
                                                        ),
                                                        // Labeled actions
                                                        // (user rule: no
                                                        // unlabeled icons
                                                        // on phone).
                                                        Wrap(
                                                          spacing: 8,
                                                          runSpacing: 8,
                                                          children: [
                                                            OutlinedButton.icon(
                                                              icon: const Icon(
                                                                Icons.edit_note,
                                                                size: 18,
                                                              ),
                                                              label: Text(
                                                                loc.t(
                                                                  'adjustStock',
                                                                ),
                                                              ),
                                                              style: OutlinedButton.styleFrom(
                                                                minimumSize:
                                                                    const Size(
                                                                      0,
                                                                      44,
                                                                    ),
                                                              ),
                                                              onPressed: () async {
                                                                final saved = await showAdjustStockDialog(
                                                                  context,
                                                                  medicineId: med
                                                                      .medicine
                                                                      .id,
                                                                  medicineName: med
                                                                      .medicine
                                                                      .name,
                                                                  baseUnit: med
                                                                      .medicine
                                                                      .baseUnit,
                                                                  batch: b,
                                                                );
                                                                if (saved) {
                                                                  _reloadAll();
                                                                }
                                                              },
                                                            ),
                                                            if (canCorrectExpiry)
                                                              OutlinedButton.icon(
                                                                icon: const Icon(
                                                                  Icons
                                                                      .event_repeat_outlined,
                                                                  size: 18,
                                                                ),
                                                                label: Text(
                                                                  loc.t(
                                                                    'editExpiryDate',
                                                                  ),
                                                                ),
                                                                style: OutlinedButton.styleFrom(
                                                                  minimumSize:
                                                                      const Size(
                                                                        0,
                                                                        44,
                                                                      ),
                                                                ),
                                                                onPressed: () =>
                                                                    _showEditBatchExpiryDialog(
                                                                      context,
                                                                      med,
                                                                      b,
                                                                    ),
                                                              ),
                                                          ],
                                                        ),
                                                      ],
                                                    ),
                                                  );
                                                }
                                                return ListTile(
                                                  dense: true,
                                                  // C-5.8: a slight start
                                                  // indent so batch rows
                                                  // read as children of
                                                  // their medicine row.
                                                  contentPadding:
                                                      const EdgeInsetsDirectional.only(
                                                        start: 32,
                                                        end: 16,
                                                      ),
                                                  leading: const Icon(
                                                    Icons.qr_code,
                                                    size: 20,
                                                  ),
                                                  title: Text(
                                                    '${loc.t('batchNumber')}: ${b.batchNumber}',
                                                  ),
                                                  subtitle: Text(
                                                    '${loc.t('expiry')}: ${AppFormatters.dateCalendar(expiryStringToDate(b.expiryDate))} | ${loc.t('purchasePrice')}: ${AppFormatters.currency(ScaledValueConverter.storageToMoney(b.purchasePrice))}',
                                                  ),
                                                  trailing: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      batchExpiryBadge(
                                                        b.expiryDate,
                                                        loc,
                                                      ),
                                                      const SizedBox(width: 8),
                                                      Text(
                                                        '${loc.t('stock')}: ${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(b.currentQuantity))}',
                                                        style: const TextStyle(
                                                          fontWeight:
                                                              FontWeight.bold,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 8),
                                                      IconButton(
                                                        icon: const Icon(
                                                          Icons.edit_note,
                                                        ),
                                                        tooltip: loc.t(
                                                          'adjustStock',
                                                        ),
                                                        onPressed: () async {
                                                          final saved =
                                                              await showAdjustStockDialog(
                                                                context,
                                                                medicineId: med
                                                                    .medicine
                                                                    .id,
                                                                medicineName: med
                                                                    .medicine
                                                                    .name,
                                                                baseUnit: med
                                                                    .medicine
                                                                    .baseUnit,
                                                                batch: b,
                                                              );
                                                          // Refresh every
                                                          // stored load:
                                                          // totals, badges
                                                          // and the tab
                                                          // lists must
                                                          // reflect the
                                                          // adjustment.
                                                          if (saved) {
                                                            _reloadAll();
                                                          }
                                                        },
                                                      ),
                                                      // Feature B: expiry-date
                                                      // correction, rendered
                                                      // only for actors with
                                                      // the Admin-only
                                                      // permission (the
                                                      // service enforces it
                                                      // regardless).
                                                      if (canCorrectExpiry)
                                                        IconButton(
                                                          icon: const Icon(
                                                            Icons
                                                                .event_repeat_outlined,
                                                          ),
                                                          tooltip: loc.t(
                                                            'editExpiryDate',
                                                          ),
                                                          onPressed: () =>
                                                              _showEditBatchExpiryDialog(
                                                                context,
                                                                med,
                                                                b,
                                                              ),
                                                        ),
                                                    ],
                                                  ),
                                                );
                                              }).toList(),
                                      );
                                    },
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Tab 2: Expiring Batches
                  Card(
                    child: FutureBuilder<List<dynamic>>(
                      future: _expiringFutureFor(pharmacyId),
                      builder: (context, snap) {
                        if (snap.connectionState == ConnectionState.waiting) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }

                        // Phase E4 (finding C-12/F-2): an error is
                        // NEVER the "all clear" empty state — that
                        // text is reserved for a successful empty
                        // result below.
                        if (snap.hasError) {
                          return LoadErrorState(onRetry: _reloadAll);
                        }

                        final batches =
                            (snap.data?[0] as List<Batche>?) ?? const [];
                        // Batch rows name their medicine (finding
                        // C-5): resolve ids against the catalogue the
                        // page already loads.
                        final nameById = <String, String>{
                          for (final m
                              in (snap.data?[1]
                                      as List<MedicineWithCategory>?) ??
                                  const [])
                            m.medicine.id: m.medicine.name,
                        };
                        if (batches.isEmpty) {
                          return Center(child: Text(loc.t('safeNoExpiring')));
                        }

                        return ListView.separated(
                          itemCount: batches.length,
                          separatorBuilder: (context, index) =>
                              const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final b = batches[index];
                            // Whole calendar days on the pharmacy
                            // calendar: a batch expiring tomorrow
                            // shows 1 day remaining at any time of
                            // day (finding C-5).
                            final daysLeft = PharmacyTime.daysUntilExpiry(
                              b.expiryDate,
                            );

                            return ListTile(
                              leading: const Icon(
                                Icons.warning,
                                color: AppColors.warning,
                              ),
                              title: Text(
                                nameById[b.medicineId] ?? b.medicineId,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                '${loc.t('batchNumber')}: ${b.batchNumber}'
                                ' | ${AppFormatters.dateCalendar(expiryStringToDate(b.expiryDate))}'
                                ' | ${loc.t('daysRemaining').replaceAll('{days}', '$daysLeft')}',
                              ),
                              trailing: StatusBadge.warning(
                                '${loc.t('remaining')}: ${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(b.currentQuantity))}',
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),

                  // Tab 3: Expired Batches (Phase E3, finding C-2)
                  Card(
                    child: FutureBuilder<List<dynamic>>(
                      future: _expiredFutureFor(pharmacyId),
                      builder: (context, snap) {
                        if (snap.connectionState == ConnectionState.waiting) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }

                        if (snap.hasError) {
                          return LoadErrorState(onRetry: _reloadAll);
                        }

                        final batches =
                            (snap.data?[0] as List<Batche>?) ?? const [];
                        final nameById = <String, String>{
                          for (final m
                              in (snap.data?[1]
                                      as List<MedicineWithCategory>?) ??
                                  const [])
                            m.medicine.id: m.medicine.name,
                        };
                        if (batches.isEmpty) {
                          return Center(child: Text(loc.t('noExpiredStock')));
                        }

                        return ListView.separated(
                          itemCount: batches.length,
                          separatorBuilder: (context, index) =>
                              const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final b = batches[index];

                            return ListTile(
                              leading: const Icon(
                                Icons.dangerous_outlined,
                                color: AppColors.error,
                              ),
                              title: Text(
                                nameById[b.medicineId] ?? b.medicineId,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                '${loc.t('batchNumber')}: ${b.batchNumber}'
                                ' | ${AppFormatters.dateCalendar(expiryStringToDate(b.expiryDate))}',
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  batchExpiryBadge(b.expiryDate, loc),
                                  const SizedBox(width: 8),
                                  Text(
                                    AppFormatters.quantity(
                                      ScaledValueConverter.storageToQuantity(
                                        b.currentQuantity,
                                      ),
                                    ),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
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

                  // Tab 4: Low Stock (Phase E3, finding C-9) — the list
                  // behind the dashboard's Low Stock card, computed by
                  // the E2-corrected DAO (usable stock only).
                  Card(
                    child: FutureBuilder<List<LowStockMedicine>>(
                      future: _lowStockFutureFor(pharmacyId),
                      builder: (context, snap) {
                        if (snap.connectionState == ConnectionState.waiting) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }

                        if (snap.hasError) {
                          return LoadErrorState(onRetry: _reloadAll);
                        }

                        final items = snap.data ?? [];
                        if (items.isEmpty) {
                          return Center(child: Text(loc.t('noLowStock')));
                        }

                        return ListView.separated(
                          itemCount: items.length,
                          separatorBuilder: (context, index) =>
                              const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final item = items[index];
                            final med = item.medicine;

                            return ListTile(
                              leading: const Icon(
                                Icons.warning_amber_rounded,
                                color: AppColors.warning,
                              ),
                              title: Text(
                                med.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                '${loc.t('usableStock')}: ${AppFormatters.quantity(item.currentStock)} ${med.baseUnit}'
                                ' | ${loc.t('reorderLevel')}: ${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(med.reorderLevel))}',
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),

                  // Tab 3: Audit Trail Transactions
                  Card(
                    child: FutureBuilder<List<InventoryTransactionWithDetails>>(
                      future: _auditFutureFor(pharmacyId),
                      builder: (context, snap) {
                        if (snap.connectionState == ConnectionState.waiting) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }

                        if (snap.hasError) {
                          return LoadErrorState(onRetry: _reloadAll);
                        }

                        final txs = snap.data ?? [];
                        if (txs.isEmpty) {
                          return Center(child: Text(loc.t('noMutations')));
                        }

                        return ListView.separated(
                          itemCount: txs.length,
                          separatorBuilder: (context, index) =>
                              const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final tx = txs[index];
                            final isPlus = tx.transaction.quantity > 0;

                            return ListTile(
                              dense: true,
                              leading: Icon(
                                isPlus
                                    ? Icons.arrow_downward
                                    : Icons.arrow_upward,
                                color: isPlus
                                    ? AppColors.success
                                    : AppColors.error,
                              ),
                              title: Text(
                                '${tx.medicine.name} (${loc.t('batch')}: ${tx.batch.batchNumber})',
                              ),
                              subtitle: Text(
                                '${tx.transaction.reason ?? loc.t(tx.transaction.transactionType.localizationKey)} • ${loc.t('byLabel')}: ${tx.createdBy?.name ?? '-'} • ${AppFormatters.dateTime(msToDateTime(tx.transaction.createdAt))}',
                              ),
                              trailing: Text(
                                '${isPlus ? "+" : ""}${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(tx.transaction.quantity))}',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: isPlus
                                      ? AppColors.success
                                      : AppColors.error,
                                ),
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
          ],
        ),
      ),
    );
  }
}
