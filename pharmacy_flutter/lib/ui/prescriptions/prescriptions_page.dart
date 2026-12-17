import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/pharmacy_time.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../../data/daos/medicine_dao.dart';
import '../../data/daos/prescription_dao.dart';
import '../../data/daos/sale_dao.dart';
import '../../data/database/database.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/patient_service.dart';
import '../../services/prescription_service.dart';
import '../../services/sale_service.dart';
import '../shared/cancel_confirmation_dialog.dart';
import '../shared/error_messages.dart';
import '../shared/pin_authorization_dialog.dart';
import '../shared/load_error_state.dart';
import '../shared/responsive.dart';
import '../shared/status_presentation.dart';

class PrescriptionsPage extends ConsumerStatefulWidget {
  const PrescriptionsPage({super.key});

  @override
  ConsumerState<PrescriptionsPage> createState() => _PrescriptionsPageState();
}

class _PrescriptionsPageState extends ConsumerState<PrescriptionsPage> {
  // Phase E4 (finding F-2): the prescriptions list stream is held
  // in state so its error state's Retry can recreate it — previously
  // a stream error left the list on a spinner forever.
  Stream<List<PrescriptionWithDetails>>? _listStream;
  String? _listPharmacyId;

  // C-5.6 presentation state: client-side filters over the
  // prescription snapshot the stream already loaded (search text,
  // status, date range). They never re-query, never touch the
  // stream, and never affect the KPI counts, which are computed
  // over the full list.
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';
  PrescriptionStatus? _statusFilter;
  _RxDateRange _dateRange = _RxDateRange.all;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Stream<List<PrescriptionWithDetails>> _listStreamFor(String pharmacyId) {
    if (_listStream == null || _listPharmacyId != pharmacyId) {
      _listPharmacyId = pharmacyId;
      _listStream = ref.read(prescriptionDaoProvider).watchAll(pharmacyId);
    }
    return _listStream!;
  }

  void _reloadList() {
    setState(() {
      _listStream = null;
    });
  }

  void _showCreatePatientDialog(BuildContext context, WidgetRef ref) {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final addressCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(loc.t('addPatient')),
        content: Form(
          key: formKey,
          // Phase E8 (finding F-5): dialog bodies scroll so short
          // viewports / large text scales can never push the
          // actions off-screen; AlertDialog keeps its action row
          // pinned while the content scrolls.
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: nameCtrl,
                  decoration: InputDecoration(
                    labelText: '${loc.t('patientFullName')} *',
                  ),
                  validator: (v) =>
                      v == null || v.trim().isEmpty ? loc.t('required') : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: phoneCtrl,
                  decoration: InputDecoration(labelText: loc.t('phone')),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: addressCtrl,
                  decoration: InputDecoration(labelText: loc.t('address')),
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
          ElevatedButton(
            onPressed: () async {
              if (!formKey.currentState!.validate()) return;
              // Phase A: patient creation goes through PatientService
              // (actor-resolved, pharmacy-scoped, audited, with a
              // collision-safe generated patient number) instead of
              // the previous direct DAO insert with its epoch-fragment
              // number, which could collide on the unique key and
              // crash this dialog.
              final actorId = ref.read(authStateProvider).currentUser?.id ?? '';
              try {
                await ref
                    .read(patientServiceProvider)
                    .createPatient(
                      actorId,
                      PatientInput(
                        firstName: nameCtrl.text.trim(),
                        phone: phoneCtrl.text,
                        address: addressCtrl.text,
                      ),
                    );
                ref.invalidate(activePatientsProvider);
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
            child: Text(loc.t('save')),
          ),
        ],
      ),
    );
  }

  void _showCreatePrescriptionDialog(
    BuildContext context,
    WidgetRef ref,
    List<Patient> patients,
    List<MedicineWithCategory> medicines,
  ) {
    final loc = AppLocalizations.of(context);
    if (patients.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.t('patientAddedFirst')),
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
    String selectedPatientId = patients.first.id;
    String selectedMedicineId = medicines.first.medicine.id;
    final doctorCtrl = TextEditingController(text: 'dr. ');
    final qtyCtrl = TextEditingController(text: '10');
    final directionsCtrl = TextEditingController(text: loc.t('defaultDosage'));

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(loc.t('addPrescriptionTitle')),
          content: SizedBox(
            width: clampedDialogWidth(ctx, 500),
            child: Form(
              key: formKey,
              // Phase E8 (finding F-5): scrollable dialog body.
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      // Phase E8 (finding F-12): expanded so the
                      // widest item ellipsizes in the field instead
                      // of overflowing the dialog at large text
                      // scales (the POS payment dropdown had the
                      // same defect).
                      isExpanded: true,
                      initialValue: selectedPatientId,
                      decoration: InputDecoration(
                        labelText: '${loc.t('patient')} *',
                      ),
                      items: patients.map((p) {
                        return DropdownMenuItem(
                          value: p.id,
                          child: Text('${p.firstName} (${p.patientNumber})'),
                        );
                      }).toList(),
                      onChanged: (v) {
                        if (v != null) setDlgState(() => selectedPatientId = v);
                      },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: doctorCtrl,
                      decoration: InputDecoration(
                        labelText: '${loc.t('doctorName')} *',
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? loc.t('required')
                          : null,
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: selectedMedicineId,
                      decoration: InputDecoration(
                        labelText: '${loc.t('prescriptionMedicine')} *',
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
                          flex: 1,
                          child: TextFormField(
                            controller: qtyCtrl,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: '${loc.t('quantity')} *',
                            ),
                            validator: (v) => double.tryParse(v ?? '') == null
                                ? loc.t('validationNumber')
                                : null,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 2,
                          child: TextFormField(
                            controller: directionsCtrl,
                            decoration: InputDecoration(
                              labelText: loc.t('directions'),
                            ),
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

                final prescriptionService = ref.read(
                  prescriptionServiceProvider,
                );
                await prescriptionService.createPrescription(
                  pharmacyId: pharmacyId,
                  patientId: selectedPatientId,
                  createdById: userId,
                  prescriberName: doctorCtrl.text.trim(),
                  prescriptionDate: DateTime.now(),
                  items: [
                    CreatePrescriptionItemInput(
                      medicineId: selectedMedicineId,
                      quantityPrescribed: double.parse(qtyCtrl.text.trim()),
                      directions: directionsCtrl.text.trim(),
                    ),
                  ],
                );
                if (context.mounted) Navigator.pop(ctx);
              },
              child: Text(loc.t('savePrescription')),
            ),
          ],
        ),
      ),
    );
  }

  void _showDispenseDialog(
    BuildContext context,
    WidgetRef ref,
    PrescriptionWithDetails prescription,
  ) {
    final loc = AppLocalizations.of(context);
    final List<DispenseItemInput> dispenseInputs = [];
    double totalEstCost = 0.0;

    for (final it in prescription.items) {
      final remaining = it.item.quantityPrescribed - it.item.quantityDispensed;
      if (remaining > 0) {
        dispenseInputs.add(
          DispenseItemInput(
            prescriptionItemId: it.item.id,
            quantityToDispense: ScaledValueConverter.storageToQuantity(
              remaining,
            ),
          ),
        );
        totalEstCost +=
            ScaledValueConverter.storageToQuantity(remaining) *
            ScaledValueConverter.storageToMoney(it.medicine.sellingPrice);
      }
    }

    if (dispenseInputs.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(loc.t('prescriptionComplete'))));
      return;
    }

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          '${loc.t('dispenseTitle')} ${prescription.prescription.prescriptionNumber}',
        ),
        // Phase E8 (finding F-5): the item list can be long — the
        // body scrolls so the dispense confirm action stays
        // reachable at short heights / large text scales.
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${loc.t('patientLabel')}: ${prescription.patient.firstName}',
              ),
              Text(
                '${loc.t('doctorLabel')}: ${prescription.prescription.prescriberName}',
              ),
              const Divider(height: 20),
              Text(
                loc.t('medicinesToDispense'),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              ...prescription.items.map((it) {
                final remaining =
                    it.item.quantityPrescribed - it.item.quantityDispensed;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    '• ${it.medicine.name} — ${AppFormatters.quantity(ScaledValueConverter.storageToQuantity(remaining))} ${it.medicine.baseUnit} (${AppFormatters.currency(ScaledValueConverter.storageToQuantity(remaining) * ScaledValueConverter.storageToMoney(it.medicine.sellingPrice))})',
                  ),
                );
              }),
              const Divider(height: 20),
              Text(
                '${loc.t('totalCost')}: ${AppFormatters.currency(totalEstCost)}',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(loc.t('cancel')),
          ),
          ElevatedButton(
            onPressed: () async {
              final authState = ref.read(authStateProvider);
              final pharmacyId = authState.currentPharmacy?.id ?? '';

              final prescriptionService = ref.read(prescriptionServiceProvider);
              try {
                // Feature D: dispensing is authorized by the sales
                // PIN of the staff member dispensing, exactly like a
                // POS sale. The shared dialog collects the PIN and
                // runs the dispense with it; the service verifies
                // the PIN and attributes the sale and the dispense
                // audit to its owner. Cancelling leaves this dialog
                // open and dispenses nothing.
                final result =
                    await showPinAuthorizationDialog<SaleWithDetails>(
                      context,
                      onAuthorize: (pin) =>
                          prescriptionService.dispensePrescription(
                            prescriptionId: prescription.prescription.id,
                            pharmacyId: pharmacyId,
                            salesPin: pin,
                            itemsToDispense: dispenseInputs,
                            payment: SalePaymentInput(
                              method: PaymentMethod.cash,
                              amount: totalEstCost,
                            ),
                          ),
                    );
                if (result == null) return;
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(loc.t('prescriptionSuccess')),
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
            },
            child: Text(loc.t('dispenseAndPay')),
          ),
        ],
      ),
    );
  }

  /// Cancellation is offered for pending / partially dispensed
  /// prescriptions to every signed-in role: the service layer authorizes
  /// Admin and Pharmacist for Permission.cancelPrescription. The dialog
  /// collects the mandatory reason; the page result refresh is automatic
  /// because the list is stream-driven.
  Future<void> _cancelPrescription(
    BuildContext context,
    WidgetRef ref,
    PrescriptionWithDetails prescription,
  ) async {
    final loc = AppLocalizations.of(context);
    final reason = await showCancelConfirmationDialog(
      context: context,
      title: loc.t('cancelPrescription'),
      message: loc.t('cancelPrescriptionMessage'),
    );
    if (reason == null || !context.mounted) return;

    final authState = ref.read(authStateProvider);
    final userId = authState.currentUser?.id ?? '';

    try {
      await ref
          .read(prescriptionServiceProvider)
          .cancelPrescription(
            prescriptionId: prescription.prescription.id,
            cancelledById: userId,
            reason: reason,
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(loc.t('prescriptionCancelledSuccess')),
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

  // -------------------------------------------------------------------
  // C-5.6 presentation helpers: KPI row, filter toolbar, and the
  // client-side filter itself. Everything below reads only the
  // prescription snapshot the existing stream delivered — no new
  // data access.
  // -------------------------------------------------------------------

  /// Pharmacy-local ms bounds for the selected date-range preset,
  /// via [PharmacyTime] — the same pharmacy calendar the reports
  /// page uses (Completion Phase B), so "today" / "last 7 days" /
  /// "this month" mean whole pharmacy-local calendar days here too.
  /// Null = unbounded (All Dates).
  ({int startMs, int endMs})? _dateRangeBounds() => switch (_dateRange) {
    _RxDateRange.all => null,
    _RxDateRange.today => PharmacyTime.todayRangeMs(),
    _RxDateRange.last7Days => PharmacyTime.daysRangeMs(7),
    _RxDateRange.last30Days => PharmacyTime.daysRangeMs(30),
    _RxDateRange.thisMonth => _thisMonthRangeMs(),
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
    PrescriptionWithDetails item,
    ({int startMs, int endMs})? bounds,
  ) {
    final status = _statusFilter;
    if (status != null && item.prescription.status != status) return false;
    if (bounds != null) {
      final ms = item.prescription.prescriptionDate;
      if (ms < bounds.startMs || ms >= bounds.endMs) return false;
    }
    final query = _searchQuery.trim().toLowerCase();
    if (query.isNotEmpty) {
      final hit =
          item.prescription.prescriptionNumber.toLowerCase().contains(query) ||
          item.patient.firstName.toLowerCase().contains(query) ||
          item.prescription.prescriberName.toLowerCase().contains(query);
      if (!hit) return false;
    }
    return true;
  }

  /// The four KPI cards, counted over the UNFILTERED snapshot:
  /// Total = every prescription; Dispensed = dispensed only;
  /// Pending = pending + partially dispensed (a partially dispensed
  /// prescription is still awaiting completion, so it is NOT
  /// counted as dispensed); Cancelled = cancelled. The four
  /// buckets partition the total exactly.
  Widget _buildKpiRow(
    AppLocalizations loc,
    List<PrescriptionWithDetails> list,
  ) {
    var dispensed = 0;
    var pending = 0;
    var cancelled = 0;
    for (final entry in list) {
      switch (entry.prescription.status) {
        case PrescriptionStatus.dispensed:
          dispensed++;
        case PrescriptionStatus.pending:
        case PrescriptionStatus.partiallyDispensed:
          pending++;
        case PrescriptionStatus.cancelled:
          cancelled++;
      }
    }
    final cards = <Widget>[
      _PrescriptionKpiCard(
        icon: Icons.description_outlined,
        background: AppColors.kpiGreen,
        iconColor: AppColors.tileGreenIcon,
        label: loc.t('totalPrescriptions'),
        value: '${list.length}',
      ),
      _PrescriptionKpiCard(
        icon: Icons.medication_outlined,
        background: AppColors.kpiYellow,
        iconColor: AppColors.tileYellowIcon,
        label: loc.t(PrescriptionStatus.dispensed.localizationKey),
        value: '$dispensed',
      ),
      _PrescriptionKpiCard(
        icon: Icons.schedule_outlined,
        background: AppColors.kpiBlue,
        iconColor: AppColors.tileBlueIcon,
        label: loc.t(PrescriptionStatus.pending.localizationKey),
        value: '$pending',
      ),
      _PrescriptionKpiCard(
        icon: Icons.cancel_outlined,
        background: AppColors.kpiPurple,
        iconColor: AppColors.tilePurpleIcon,
        label: loc.t(PrescriptionStatus.cancelled.localizationKey),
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
  /// the dropdown value, as in the C-5.5/C-5.6 reference toolbar.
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
        hintText: loc.t('prescriptionsSearchHint'),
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
      child: DropdownButton<_RxDateRange>(
        value: _dateRange,
        isExpanded: true,
        isDense: true,
        style: dropdownStyle,
        underline: const SizedBox.shrink(),
        items: [
          DropdownMenuItem(
            value: _RxDateRange.all,
            child: Text(loc.t('allDates'), overflow: TextOverflow.ellipsis),
          ),
          DropdownMenuItem(
            value: _RxDateRange.today,
            child: Text(loc.t('today'), overflow: TextOverflow.ellipsis),
          ),
          DropdownMenuItem(
            value: _RxDateRange.last7Days,
            child: Text(loc.t('last7Days'), overflow: TextOverflow.ellipsis),
          ),
          DropdownMenuItem(
            value: _RxDateRange.last30Days,
            child: Text(loc.t('last30Days'), overflow: TextOverflow.ellipsis),
          ),
          DropdownMenuItem(
            value: _RxDateRange.thisMonth,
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
      child: DropdownButton<PrescriptionStatus?>(
        value: _statusFilter,
        isExpanded: true,
        isDense: true,
        style: dropdownStyle,
        underline: const SizedBox.shrink(),
        items: [
          DropdownMenuItem<PrescriptionStatus?>(
            value: null,
            child: Text(loc.t('allStatus'), overflow: TextOverflow.ellipsis),
          ),
          for (final status in PrescriptionStatus.values)
            DropdownMenuItem<PrescriptionStatus?>(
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

  /// Phone-width (<600dp available) prescription card. The desktop
  /// pseudo-table squeezed six flex columns onto a 360dp phone:
  /// the cancel action overflowed the right edge by ~48px and the
  /// status badge / date / Rx number wrapped mid-word (user
  /// screenshot, Galaxy A32). The card stacks the same fields and
  /// gives dispense/cancel full-width labelled >=44dp targets.
  Widget _mobilePrescriptionCard(
    AppLocalizations loc,
    PrescriptionWithDetails item,
  ) {
    final canDispense =
        item.prescription.status == PrescriptionStatus.pending ||
        item.prescription.status == PrescriptionStatus.partiallyDispensed;
    Widget field(String label, String value) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label: ',
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
              ),
            ),
            TextSpan(text: value, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );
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
                  item.prescription.prescriptionNumber,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              prescriptionStatusBadge(item.prescription.status, loc),
            ],
          ),
          field(loc.t('patientLabel'), item.patient.firstName),
          field(loc.t('doctorName'), item.prescription.prescriberName),
          field(
            loc.t('date'),
            AppFormatters.date(
              msToDateTime(item.prescription.prescriptionDate),
            ),
          ),
          if (canDispense) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Tooltip(
                    message: loc.t('dispensing'),
                    child: ElevatedButton.icon(
                      icon: const Icon(
                        Icons.medical_services_outlined,
                        size: 18,
                      ),
                      label: Text(
                        loc.t('dispensing'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                      ),
                      onPressed: () => _showDispenseDialog(context, ref, item),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Tooltip(
                    message: loc.t('cancelPrescription'),
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.cancel_outlined, size: 18),
                      label: Text(
                        loc.t('cancel'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        foregroundColor: AppColors.error,
                      ),
                      onPressed: () => _cancelPrescription(context, ref, item),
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
    final medicineDao = ref.watch(medicineDaoProvider);
    final activePatients =
        ref.watch(activePatientsProvider).valueOrNull ?? const <Patient>[];
    final loc = AppLocalizations.of(context);
    final compact = AppBreakpoints.isCompactWidth(
      MediaQuery.sizeOf(context).width,
    );

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: Padding(
        padding: EdgeInsets.all(compact ? 16 : 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header Row
            // The patient picker lists ACTIVE patients only, loaded
            // through PatientService (Phase A) rather than the raw
            // patient stream: deactivated patients can no longer be
            // picked for a new prescription.
            StreamBuilder<List<MedicineWithCategory>>(
              stream: medicineDao.watchAll(pharmacyId),
              builder: (context, medSnap) {
                final medicines = medSnap.data ?? [];
                final patients = activePatients;

                // C-10: the tile, the title and the two action
                // buttons cannot share one row at phone widths
                // (their fixed widths alone exceed 360 px), so
                // below 700 px available the buttons wrap
                // underneath the title. At 700 px and above the
                // original single row is kept, unchanged.
                final headerTitle = Row(
                  children: [
                    // C-5.6: emerald icon tile, matching the other
                    // redesigned module headers.
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.description_outlined,
                        color: Colors.white,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    // Phase E8 (finding F-12): the title block
                    // flexes and ellipsizes — with the action
                    // buttons at intrinsic width, the un-flexed
                    // header overflowed narrow viewports and
                    // 130% text scale.
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            loc.t('prescriptions'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            loc.t('prescriptionsSubtitle'),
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
                    icon: const Icon(Icons.person_add_outlined),
                    label: Text(loc.t('newPatient')),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: AppColors.surface,
                    ),
                    onPressed: () => _showCreatePatientDialog(context, ref),
                  ),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.add),
                    label: Text(loc.t('newRx')),
                    onPressed: () => _showCreatePrescriptionDialog(
                      context,
                      ref,
                      patients,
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
            ),
            const SizedBox(height: 20),

            // Prescriptions section (C-5.6): the list stream now
            // wraps the KPI row and the filter toolbar as well as
            // the table — all three read the same snapshot, so the
            // loading spinner and the E4 error state cover the
            // whole section.
            Expanded(
              child: StreamBuilder<List<PrescriptionWithDetails>>(
                stream: _listStreamFor(pharmacyId),
                builder: (context, snapshot) {
                  // Phase E4 (finding F-2): error state with Retry
                  // instead of a spinner that never ends.
                  if (snapshot.hasError) {
                    return LoadErrorState(onRetry: _reloadList);
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }

                  final list = snapshot.data!;
                  final bounds = _dateRangeBounds();
                  final filtered = list
                      .where((entry) => _matchesFilters(entry, bounds))
                      .toList();

                  final tableCard = Card(
                    child: list.isEmpty
                        ? Center(child: Text(loc.t('noPrescriptions')))
                        : filtered.isEmpty
                        ? Center(child: Text(loc.t('noData')))
                        : ListView.separated(
                            itemCount: filtered.length + 1,
                            separatorBuilder: (context, index) =>
                                const Divider(height: 1),
                            itemBuilder: (context, index) {
                              if (index == 0) {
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
                                          loc.t('prescriptionNumber'),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 2,
                                        child: Text(
                                          loc.t('patientLabel'),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 3,
                                        child: Text(
                                          loc.t('doctorName'),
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
                              final canDispense =
                                  item.prescription.status ==
                                      PrescriptionStatus.pending ||
                                  item.prescription.status ==
                                      PrescriptionStatus.partiallyDispensed;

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
                                        item.prescription.prescriptionNumber,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Text(item.patient.firstName),
                                    ),
                                    Expanded(
                                      flex: 3,
                                      child: Text(
                                        item.prescription.prescriberName,
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Text(
                                        AppFormatters.date(
                                          msToDateTime(
                                            item.prescription.prescriptionDate,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Align(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: prescriptionStatusBadge(
                                          item.prescription.status,
                                          loc,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: canDispense
                                          ? Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                IconButton(
                                                  icon: const Icon(
                                                    Icons
                                                        .medical_services_outlined,
                                                  ),
                                                  tooltip: loc.t('dispensing'),
                                                  onPressed: () =>
                                                      _showDispenseDialog(
                                                        context,
                                                        ref,
                                                        item,
                                                      ),
                                                ),
                                                IconButton(
                                                  icon: const Icon(
                                                    Icons.cancel_outlined,
                                                  ),
                                                  tooltip: loc.t(
                                                    'cancelPrescription',
                                                  ),
                                                  style: IconButton.styleFrom(
                                                    foregroundColor:
                                                        AppColors.error,
                                                  ),
                                                  onPressed: () =>
                                                      _cancelPrescription(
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

                  // Phone widths get stacked cards instead of the
                  // six-column table (see _mobilePrescriptionCard);
                  // at 600dp and above the table is unchanged.
                  final responsiveTableCard = LayoutBuilder(
                    builder: (context, constraints) {
                      if (constraints.maxWidth >= 600) return tableCard;
                      return Card(
                        child: list.isEmpty
                            ? Center(child: Text(loc.t('noPrescriptions')))
                            : filtered.isEmpty
                            ? Center(child: Text(loc.t('noData')))
                            : ListView.separated(
                                itemCount: filtered.length,
                                separatorBuilder: (context, index) =>
                                    const Divider(height: 1),
                                itemBuilder: (context, index) =>
                                    _mobilePrescriptionCard(
                                      loc,
                                      filtered[index],
                                    ),
                              ),
                      );
                    },
                  );

                  // Short viewports (e.g. 760x540, or 900x600 at 130%
                  // text scale): the KPI row + toolbar would squeeze
                  // the table into a sliver too short to build its
                  // first data row. Below 640 px of section height
                  // the whole section scrolls instead, and the table
                  // keeps a usable fixed height (C-5.5 pattern).
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      if (constraints.maxHeight < 640) {
                        return SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildKpiRow(loc, list),
                              const SizedBox(height: 16),
                              _buildToolbar(loc),
                              const SizedBox(height: 16),
                              SizedBox(height: 320, child: responsiveTableCard),
                            ],
                          ),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildKpiRow(loc, list),
                          const SizedBox(height: 16),
                          _buildToolbar(loc),
                          const SizedBox(height: 16),
                          Expanded(child: responsiveTableCard),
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

/// C-5.6 toolbar date-range presets (client-side filter only).
enum _RxDateRange { all, today, last7Days, last30Days, thisMonth }

/// C-5.6 pastel KPI card (page-local, following the C-5.3/C-5.5
/// summary card pattern): a white icon tile on a pastel background,
/// a muted label, and a large count. Counts only — no comparison
/// or trend line is ever shown, because no honest historical
/// baseline exists on this page.
class _PrescriptionKpiCard extends StatelessWidget {
  final IconData icon;
  final Color background;
  final Color iconColor;
  final String label;
  final String value;

  const _PrescriptionKpiCard({
    required this.icon,
    required this.background,
    required this.iconColor,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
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
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 20, color: iconColor),
            ),
            const SizedBox(width: 12),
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
