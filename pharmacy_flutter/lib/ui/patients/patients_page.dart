import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../../data/database/database.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/patient_service.dart';
import '../shared/error_messages.dart';
import '../shared/responsive.dart';
import '../shared/status_badge.dart';

/// Dedicated Patients page (Completion Phase A).
///
/// All reads and mutations go through [PatientService]: the service
/// resolves the actor, enforces permission-level authorization for
/// both roles, scopes every record to the actor's pharmacy, and
/// writes the audit row in the same transaction as the mutation.
/// This page never touches a DAO directly.
class PatientsPage extends ConsumerStatefulWidget {
  const PatientsPage({super.key});

  @override
  ConsumerState<PatientsPage> createState() => _PatientsPageState();
}

enum _PatientFilter { all, active, inactive }

class _PatientsPageState extends ConsumerState<PatientsPage> {
  final _searchController = TextEditingController();
  _PatientFilter _filter = _PatientFilter.all;
  Future<List<Patient>>? _future;

  // C-5.7: client-side pagination over the service-loaded list
  // (presentation only, C-5.3 pattern).
  int _page = 1;
  int _pageSize = 10;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String get _actorId => ref.read(authStateProvider).currentUser?.id ?? '';

  Future<List<Patient>> _load() async {
    final service = ref.read(patientServiceProvider);
    final query = _searchController.text.trim();
    final patients = await service.listPatients(
      _actorId,
      search: query.isEmpty ? null : query,
      activeOnly: _filter == _PatientFilter.active,
    );
    if (_filter == _PatientFilter.inactive) {
      return patients.where((p) => !p.isActive).toList();
    }
    return patients;
  }

  void _reload() {
    setState(() {
      _future = _load();
    });
  }

  void _afterMutation() {
    _reload();
    // Keep the prescription patient picker (active patients) fresh.
    ref.invalidate(activePatientsProvider);
  }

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
  // Create / edit
  // ---------------------------------------------------------------------

  void _showPatientFormDialog({Patient? existing}) {
    final loc = AppLocalizations.of(context);
    final formKey = GlobalKey<FormState>();
    final firstNameCtrl = TextEditingController(
      text: existing?.firstName ?? '',
    );
    final lastNameCtrl = TextEditingController(text: existing?.lastName ?? '');
    final phoneCtrl = TextEditingController(text: existing?.phone ?? '');
    final addressCtrl = TextEditingController(text: existing?.address ?? '');
    final notesCtrl = TextEditingController(text: existing?.notes ?? '');
    String? selectedSex = existing?.sex;
    DateTime? dob = existing?.dateOfBirth == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            existing!.dateOfBirth!,
            isUtc: true,
          );

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(
            existing == null ? loc.t('addPatient') : loc.t('editPatient'),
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
                      controller: firstNameCtrl,
                      decoration: InputDecoration(
                        labelText: '${loc.t('firstName')} *',
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? loc.t('required')
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: lastNameCtrl,
                      decoration: InputDecoration(labelText: loc.t('lastName')),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String?>(
                            isExpanded: true,
                            initialValue: selectedSex,
                            decoration: InputDecoration(
                              labelText: loc.t('sex'),
                            ),
                            items: [
                              DropdownMenuItem<String?>(
                                value: null,
                                child: Text('-'),
                              ),
                              DropdownMenuItem<String?>(
                                value: 'male',
                                child: Text(loc.t('sexMale')),
                              ),
                              DropdownMenuItem<String?>(
                                value: 'female',
                                child: Text(loc.t('sexFemale')),
                              ),
                              DropdownMenuItem<String?>(
                                value: 'other',
                                child: Text(loc.t('sexOther')),
                              ),
                            ],
                            onChanged: (v) =>
                                setDlgState(() => selectedSex = v),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: InkWell(
                            onTap: () async {
                              final picked = await showDatePicker(
                                context: ctx,
                                initialDate:
                                    dob ??
                                    DateTime.now().subtract(
                                      const Duration(days: 365 * 30),
                                    ),
                                firstDate: DateTime(1900),
                                lastDate: DateTime.now(),
                              );
                              if (picked != null) {
                                setDlgState(
                                  () => dob = DateTime.utc(
                                    picked.year,
                                    picked.month,
                                    picked.day,
                                  ),
                                );
                              }
                            },
                            child: InputDecorator(
                              decoration: InputDecoration(
                                labelText: loc.t('dateOfBirth'),
                                suffixIcon: const Icon(
                                  Icons.calendar_today_outlined,
                                  size: 18,
                                ),
                              ),
                              child: Text(
                                dob == null
                                    ? '-'
                                    : AppFormatters.dateCalendar(dob!),
                              ),
                            ),
                          ),
                        ),
                        if (dob != null)
                          IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            tooltip: loc.t('clear'),
                            onPressed: () => setDlgState(() => dob = null),
                          ),
                      ],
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
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: notesCtrl,
                      decoration: InputDecoration(labelText: loc.t('notes')),
                      maxLines: 2,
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
                final input = PatientInput(
                  firstName: firstNameCtrl.text,
                  lastName: lastNameCtrl.text,
                  dateOfBirthMs: dob?.millisecondsSinceEpoch,
                  sex: selectedSex,
                  phone: phoneCtrl.text,
                  address: addressCtrl.text,
                  notes: notesCtrl.text,
                );
                try {
                  final service = ref.read(patientServiceProvider);
                  if (existing == null) {
                    await service.createPatient(_actorId, input);
                  } else {
                    await service.updatePatient(_actorId, existing.id, input);
                  }
                  if (ctx.mounted) Navigator.pop(ctx);
                  _showSuccess(
                    existing == null
                        ? loc.t('patientCreated')
                        : loc.t('patientUpdated'),
                  );
                  _afterMutation();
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

  // ---------------------------------------------------------------------
  // Activation
  // ---------------------------------------------------------------------

  Future<void> _toggleActive(Patient patient) async {
    final loc = AppLocalizations.of(context);
    final activating = !patient.isActive;
    final confirmed = await _confirm(
      activating ? loc.t('activate') : loc.t('deactivate'),
      activating
          ? loc.t('activatePatientConfirm')
          : loc.t('deactivatePatientConfirm'),
    );
    if (!confirmed) return;
    try {
      await ref
          .read(patientServiceProvider)
          .setPatientActive(_actorId, patient.id, activating);
      _showSuccess(
        activating ? loc.t('patientActivated') : loc.t('patientDeactivated'),
      );
      _afterMutation();
    } catch (e) {
      _showError(e);
    }
  }

  // ---------------------------------------------------------------------
  // Details / history
  // ---------------------------------------------------------------------

  String _sexLabel(AppLocalizations loc, String? sex) {
    switch (sex) {
      case 'male':
        return loc.t('sexMale');
      case 'female':
        return loc.t('sexFemale');
      case 'other':
        return loc.t('sexOther');
      default:
        return '-';
    }
  }

  String _fullName(Patient p) => [
    p.firstName,
    p.lastName,
  ].where((s) => s != null && s.isNotEmpty).join(' ');

  void _showDetailsDialog(Patient patient) {
    final loc = AppLocalizations.of(context);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(loc.t('patientDetails')),
        content: SizedBox(
          // Phase E8 (finding F-14): clamp the fixed 640 px width
          // to the viewport on narrow screens.
          width: clampedDialogWidth(ctx, 640),
          child: FutureBuilder<PatientHistory>(
            future: ref
                .read(patientServiceProvider)
                .getPatientHistory(_actorId, patient.id),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const SizedBox(
                  height: 200,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (snapshot.hasError) {
                return SizedBox(
                  height: 200,
                  child: Center(child: Text(loc.t('patientsLoadFailed'))),
                );
              }
              final history = snapshot.data!;
              final p = history.patient;
              return SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _fullName(p),
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        // Flexible so a long status label wraps
                        // inside the badge instead of overflowing
                        // the clamped phone dialog.
                        Flexible(
                          child: p.isActive
                              ? StatusBadge.success(loc.t('active'))
                              : StatusBadge.warning(loc.t('inactive')),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _detailRow(loc.t('patientNumber'), p.patientNumber),
                    _detailRow(
                      loc.t('dateOfBirth'),
                      p.dateOfBirth == null
                          ? '-'
                          : AppFormatters.dateCalendar(
                              DateTime.fromMillisecondsSinceEpoch(
                                p.dateOfBirth!,
                                isUtc: true,
                              ),
                            ),
                    ),
                    _detailRow(loc.t('sex'), _sexLabel(loc, p.sex)),
                    _detailRow(loc.t('phone'), p.phone ?? '-'),
                    _detailRow(loc.t('address'), p.address ?? '-'),
                    _detailRow(loc.t('notes'), p.notes ?? '-'),
                    const Divider(height: 28),
                    Text(
                      loc.t('prescriptionHistory'),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (history.prescriptions.isEmpty)
                      Text(
                        loc.t('noPrescriptionHistory'),
                        style: const TextStyle(color: AppColors.textSecondary),
                      )
                    else
                      ...history.prescriptions.map(
                        (h) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Text(
                                      h.prescription.prescriptionNumber,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: StatusBadge.info(
                                      loc.t(
                                        h.prescription.status.localizationKey,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              Text(
                                '${h.prescription.prescriberName} • '
                                '${AppFormatters.date(msToDateTime(h.prescription.prescriptionDate))}',
                                style: const TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    const Divider(height: 28),
                    Text(
                      loc.t('transactionHistory'),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (history.sales.isEmpty)
                      Text(
                        loc.t('noTransactionHistory'),
                        style: const TextStyle(color: AppColors.textSecondary),
                      )
                    else
                      ...history.sales.map(
                        (h) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Text(
                                      h.sale.invoiceNumber,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    AppFormatters.currency(
                                      ScaledValueConverter.storageToMoney(
                                        h.sale.total,
                                      ),
                                    ),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    AppFormatters.dateTime(
                                      msToDateTime(h.sale.saleDate),
                                    ),
                                    style: const TextStyle(
                                      color: AppColors.textSecondary,
                                      fontSize: 12,
                                    ),
                                  ),
                                  StatusBadge.info(
                                    loc.t(h.sale.status.localizationKey),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    const SizedBox(height: 12),
                    Text(
                      loc.t('historyUnlinkedNote'),
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(loc.t('close')),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: MediaQuery.sizeOf(context).width < 600 ? 104 : 150,
            child: Text(
              label,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
              ),
            ),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Page (C-5.7 visual redesign: presentation only — the header,
  // toolbar pills, table rows, avatars and pagination below render
  // the same service-loaded list through the same handlers)
  // ---------------------------------------------------------------------

  /// Pastel avatar palette (C-5.2 tile pairs), cycled
  /// deterministically by patient number so a patient keeps the
  /// same avatar colour on every load.
  static const List<(Color, Color)> _avatarPalette = [
    (AppColors.tileGreen, AppColors.tileGreenIcon),
    (AppColors.tileYellow, AppColors.tileYellowIcon),
    (AppColors.tileBlue, AppColors.tileBlueIcon),
    (AppColors.tilePurple, AppColors.tilePurpleIcon),
    (AppColors.tilePink, AppColors.tilePinkIcon),
  ];

  /// Initials rule: two or more name parts → first letter of the
  /// first part + first letter of the last part; a single name →
  /// its first two letters (or its only letter).
  Widget _avatar(Patient patient) {
    final parts = _fullName(
      patient,
    ).split(' ').where((s) => s.isNotEmpty).toList();
    final String initials;
    if (parts.length >= 2) {
      initials = '${parts.first[0]}${parts.last[0]}';
    } else if (parts.isEmpty) {
      initials = '?';
    } else if (parts.first.length >= 2) {
      initials = parts.first.substring(0, 2);
    } else {
      initials = parts.first;
    }
    final hash = patient.patientNumber.codeUnits.fold<int>(
      0,
      (sum, unit) => sum + unit,
    );
    final (background, foreground) =
        _avatarPalette[hash % _avatarPalette.length];
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: background, shape: BoxShape.circle),
      child: Center(
        child: Text(
          initials.toUpperCase(),
          style: TextStyle(
            color: foreground,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _statusBadge(AppLocalizations loc, Patient patient) {
    if (patient.isActive) {
      return StatusBadge.success(loc.t('active'));
    }
    // C-5.7: the reference renders Inactive as a neutral grey pill
    // (the previous amber warning tone read as an alert state).
    return StatusBadge(
      label: loc.t('inactive'),
      backgroundColor: AppColors.background,
      textColor: AppColors.textMuted,
    );
  }

  Widget _filterPill({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? AppColors.lightEmerald : AppColors.surface,
      borderRadius: BorderRadius.circular(24),
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: selected ? AppColors.lightEmerald : AppColors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (selected) ...[
                const Icon(Icons.check, size: 16, color: AppColors.primary),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: TextStyle(
                  color: selected ? AppColors.primary : AppColors.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tableHeader(AppLocalizations loc) {
    Text headerCell(String key) => Text(
      loc.t(key),
      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
    );
    return Container(
      color: AppColors.background,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(flex: 4, child: headerCell('patientLabel')),
          Expanded(flex: 2, child: headerCell('patientNumber')),
          Expanded(flex: 2, child: headerCell('phone')),
          Expanded(flex: 2, child: headerCell('status')),
          Expanded(flex: 3, child: headerCell('action')),
        ],
      ),
    );
  }

  Widget _patientRow(AppLocalizations loc, Patient patient) {
    return InkWell(
      onTap: () => _showDetailsDialog(patient),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Expanded(
              flex: 4,
              child: Row(
                children: [
                  _avatar(patient),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _fullName(patient),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(flex: 2, child: Text(patient.patientNumber)),
            Expanded(flex: 2, child: Text(patient.phone ?? '-')),
            Expanded(
              flex: 2,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: _statusBadge(loc, patient),
              ),
            ),
            Expanded(
              flex: 3,
              // C-10: the three 36 px action buttons cannot fit
              // this flex cell at phone widths; a Wrap lets them
              // flow to a second line there and renders as the
              // same single row wherever they fit.
              child: Wrap(children: _patientActions(loc, patient, 36)),
            ),
          ],
        ),
      ),
    );
  }

  /// The details / edit / activate-deactivate actions, shared by
  /// the desktop table row (36dp) and the phone card (44dp).
  List<Widget> _patientActions(
    AppLocalizations loc,
    Patient patient,
    double size,
  ) {
    IconButton action(IconData icon, String tooltip, VoidCallback onPressed) {
      return IconButton(
        icon: Icon(icon, size: 20),
        tooltip: tooltip,
        style: IconButton.styleFrom(
          minimumSize: Size(size, size),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: onPressed,
      );
    }

    return [
      action(
        Icons.visibility_outlined,
        loc.t('patientDetails'),
        () => _showDetailsDialog(patient),
      ),
      action(
        Icons.edit_outlined,
        loc.t('editPatient'),
        () => _showPatientFormDialog(existing: patient),
      ),
      action(
        patient.isActive ? Icons.block_outlined : Icons.check_circle_outlined,
        patient.isActive ? loc.t('deactivate') : loc.t('activate'),
        () => _toggleActive(patient),
      ),
    ];
  }

  /// Phone-width (<600dp available) patient card. The desktop
  /// five-column table squeezed name/number/phone/badge/actions
  /// into 360dp (37px overflow, badge and phone wrapping
  /// mid-token); the card stacks the same fields with 44dp
  /// action targets.
  Widget _mobilePatientRow(AppLocalizations loc, Patient patient) {
    return InkWell(
      onTap: () => _showDetailsDialog(patient),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _avatar(patient),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _fullName(patient),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        patient.patientNumber,
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                      Text(
                        patient.phone ?? '-',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _statusBadge(loc, patient),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.visibility_outlined, size: 18),
                  label: Text(loc.t('patientDetails')),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 44),
                  ),
                  onPressed: () => _showDetailsDialog(patient),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: Text(loc.t('editPatient')),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 44),
                  ),
                  onPressed: () => _showPatientFormDialog(existing: patient),
                ),
                OutlinedButton.icon(
                  icon: Icon(
                    patient.isActive
                        ? Icons.block_outlined
                        : Icons.check_circle_outlined,
                    size: 18,
                  ),
                  label: Text(
                    patient.isActive ? loc.t('deactivate') : loc.t('activate'),
                  ),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    foregroundColor: patient.isActive
                        ? AppColors.error
                        : AppColors.primary,
                  ),
                  onPressed: () => _toggleActive(patient),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _tableCard(AppLocalizations loc) {
    return Card(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final mobile = constraints.maxWidth < 600;
          return FutureBuilder<List<Patient>>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(loc.t('patientsLoadFailed')),
                      const SizedBox(height: 12),
                      ElevatedButton(
                        onPressed: _reload,
                        child: Text(loc.t('retry')),
                      ),
                    ],
                  ),
                );
              }
              final patients = snapshot.data ?? [];
              if (patients.isEmpty) {
                final searching =
                    _searchController.text.trim().isNotEmpty ||
                    _filter != _PatientFilter.all;
                return Center(
                  child: Text(
                    searching ? loc.t('noPatientsMatch') : loc.t('noPatients'),
                  ),
                );
              }
              final total = patients.length;
              final pageCount = math.max(1, (total / _pageSize).ceil());
              final page = _page.clamp(1, pageCount);
              final start = (page - 1) * _pageSize;
              final end = math.min(start + _pageSize, total);
              final pageItems = patients.sublist(start, end);
              return Column(
                children: [
                  if (!mobile) ...[_tableHeader(loc), const Divider(height: 1)],
                  Expanded(
                    child: ListView.separated(
                      itemCount: pageItems.length,
                      separatorBuilder: (context, index) =>
                          const Divider(height: 1),
                      itemBuilder: (context, index) => mobile
                          ? _mobilePatientRow(loc, pageItems[index])
                          : _patientRow(loc, pageItems[index]),
                    ),
                  ),
                  _paginationFooter(
                    loc: loc,
                    page: page,
                    pageCount: pageCount,
                    total: total,
                    start: start,
                    end: end,
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Pagination footer (client-side over the loaded list, C-5.3
  // pattern; page sizes 10/25/50 with 10 as the reference default)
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
        .t('showingPatientsRange')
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
          final controls = <Widget>[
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
                DropdownMenuItem(value: 10, child: Text('10')),
                DropdownMenuItem(value: 25, child: Text('25')),
                DropdownMenuItem(value: 50, child: Text('50')),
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
          // Phone widths: every pagination control stays visible
          // (user rule: nothing hidden behind horizontal scroll) —
          // the controls wrap under the range label instead.
          // Wider layouts are unchanged.
          if (constraints.maxWidth < 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                rangeLabel,
                const SizedBox(height: 4),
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

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final compact = AppBreakpoints.isCompactWidth(
      MediaQuery.sizeOf(context).width,
    );

    final headerTitle = Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(
            Icons.people_outlined,
            color: Colors.white,
            size: 24,
          ),
        ),
        const SizedBox(width: 14),
        // Phase E8 (finding F-12): title block flexes + ellipsizes
        // (same header fix as the other list pages).
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                loc.t('patients'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                loc.t('patientsSubtitle'),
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
    final newPatientButton = ElevatedButton.icon(
      icon: const Icon(Icons.person_add_outlined),
      label: Text(loc.t('newPatient')),
      onPressed: () => _showPatientFormDialog(),
    );
    // Phone widths: the button cannot share the title row without
    // crushing the title, so it wraps underneath (prescriptions
    // header pattern). >=700dp keeps the original single row.
    final header = LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 700) {
          return Row(
            children: [
              Expanded(child: headerTitle),
              const SizedBox(width: 12),
              newPatientButton,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [headerTitle, const SizedBox(height: 12), newPatientButton],
        );
      },
    );

    final searchField = TextField(
      controller: _searchController,
      decoration: InputDecoration(
        hintText: loc.t('searchPatientsHint'),
        prefixIcon: const Icon(Icons.search),
        suffixIcon: _searchController.text.isNotEmpty
            ? IconButton(
                icon: const Icon(Icons.clear, size: 20),
                tooltip: loc.t('clear'),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _page = 1);
                  _reload();
                },
              )
            : null,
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
        isDense: true,
      ),
      onChanged: (_) {
        setState(() => _page = 1);
        _reload();
      },
    );

    void selectFilter(_PatientFilter filter) {
      setState(() {
        _filter = filter;
        _page = 1;
      });
      _reload();
    }

    final pills = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _filterPill(
          label: loc.t('filterAll'),
          selected: _filter == _PatientFilter.all,
          onTap: () => selectFilter(_PatientFilter.all),
        ),
        _filterPill(
          label: loc.t('active'),
          selected: _filter == _PatientFilter.active,
          onTap: () => selectFilter(_PatientFilter.active),
        ),
        _filterPill(
          label: loc.t('inactive'),
          selected: _filter == _PatientFilter.inactive,
          onTap: () => selectFilter(_PatientFilter.inactive),
        ),
      ],
    );

    final toolbar = compact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [searchField, const SizedBox(height: 12), pills],
          )
        : Row(
            children: [
              Expanded(child: searchField),
              const SizedBox(width: 12),
              pills,
            ],
          );

    final tableCard = _tableCard(loc);

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: Padding(
        padding: EdgeInsets.all(compact ? 16 : 24),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Short viewports: the header + toolbar would squeeze
            // the table into a sliver too short to build its first
            // data row. Below 640 px of content height the page
            // scrolls as one and the table keeps a usable fixed
            // height (C-5.5/C-5.6 pattern).
            if (constraints.maxHeight < 640) {
              return SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    const SizedBox(height: 16),
                    toolbar,
                    const SizedBox(height: 16),
                    SizedBox(height: 320, child: tableCard),
                  ],
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                const SizedBox(height: 16),
                toolbar,
                const SizedBox(height: 16),
                Expanded(child: tableCard),
              ],
            );
          },
        ),
      ),
    );
  }
}
