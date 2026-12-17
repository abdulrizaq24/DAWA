import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/audit_log_service.dart';
import '../../services/authorization_service.dart';
import '../shared/load_error_state.dart';

/// Dropdown value standing for system-generated audit rows (no acting
/// user). User ids are UUIDs, so this sentinel can never collide.
const _systemActorValue = '__system__';

/// Admin-only Audit Log Viewer (Phase E5, decision D-4).
///
/// This page is a UI safeguard only: every read goes through
/// [AuditLogService], which re-authorizes the actor with
/// [Permission.viewAuditLog] on every call, scopes to the actor's own
/// pharmacy, and returns sanitized DTOs — raw audit payloads never
/// reach this widget. A pharmacist who somehow lands here gets the
/// generic load-error state, because the service refuses the read;
/// the router guard and the hidden sidebar entry are additional
/// layers, not the enforcement.
///
/// This is the security/management audit trail (user, patient-record,
/// master-data, settings, backup/restore, cancellation, and
/// blocked-sale events). It is NOT the Inventory stock-movement
/// history, and — as the on-page notice states — it does not contain
/// normal sales, dispensing, or receiving operations.
class AuditLogPage extends ConsumerStatefulWidget {
  const AuditLogPage({super.key});

  @override
  ConsumerState<AuditLogPage> createState() => _AuditLogPageState();
}

class _AuditLogPageState extends ConsumerState<AuditLogPage> {
  // Filters.
  String? _action;
  String? _actorValue;
  DateTime? _fromDay;
  DateTime? _toDay;

  // Loaded data (page 0 replaces; Load More appends).
  List<AuditLogEntryView> _entries = const [];
  List<AuditActorOption> _actorOptions = const [];
  int _totalCount = 0;
  int _page = 0;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _failed = false;

  AuditLogService get _service => ref.read(auditLogServiceProvider);

  String? get _actorId => ref.read(authStateProvider).currentUser?.id;

  @override
  void initState() {
    super.initState();
    _loadFirstPage();
    _loadActorOptions();
  }

  Future<void> _loadActorOptions() async {
    final actorId = _actorId;
    if (actorId == null) return;
    try {
      final options = await _service.getActorOptions(actorId);
      if (!mounted) return;
      setState(() => _actorOptions = options);
    } on Object {
      // The actor filter simply stays at All/System; the entries
      // load reports any real authorization problem.
    }
  }

  Future<void> _loadFirstPage() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    final actorId = _actorId;
    if (actorId == null) {
      setState(() {
        _loading = false;
        _failed = true;
      });
      return;
    }
    try {
      final result = await _service.getEntries(
        actorId,
        action: _action,
        actorIdFilter: _actorValue == _systemActorValue ? null : _actorValue,
        systemOnly: _actorValue == _systemActorValue,
        fromDay: _fromDay,
        toDay: _toDay,
        page: 0,
      );
      if (!mounted) return;
      setState(() {
        _entries = result.entries;
        _totalCount = result.totalCount;
        _page = 0;
        _hasMore = result.hasMore;
        _loading = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Future<void> _loadMore() async {
    final actorId = _actorId;
    if (actorId == null || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final result = await _service.getEntries(
        actorId,
        action: _action,
        actorIdFilter: _actorValue == _systemActorValue ? null : _actorValue,
        systemOnly: _actorValue == _systemActorValue,
        fromDay: _fromDay,
        toDay: _toDay,
        page: _page + 1,
      );
      if (!mounted) return;
      setState(() {
        _entries = [..._entries, ...result.entries];
        _totalCount = result.totalCount;
        _page = result.page;
        _hasMore = result.hasMore;
        _loadingMore = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).t('loadError'))),
      );
    }
  }

  void _filtersChanged() {
    _loadFirstPage();
  }

  Future<void> _pickDate({required bool isFrom}) async {
    final current = isFrom ? _fromDay : _toDay;
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      if (isFrom) {
        _fromDay = picked;
      } else {
        _toDay = picked;
      }
    });
    _filtersChanged();
  }

  String _actionLabel(AppLocalizations loc, AuditLogEntryView entry) {
    final label = loc.t(entry.actionLabelKey);
    // AppLocalizations.t falls back to the key itself for unknown
    // actions (e.g. rows written by another version): show the
    // generic label and keep the raw code as secondary text instead.
    return label == entry.actionLabelKey ? loc.t('auditActionUnknown') : label;
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);

    // Filter controls (C-5.13): the same widgets with the same
    // items, values, and callbacks as before, built once here so the
    // toolbar card below can arrange them in one row on wide windows
    // and stacked on narrow ones. The date buttons gain the series'
    // tinted style; their labels and _pickDate calls are unchanged.
    final actionFilter = DropdownButtonFormField<String?>(
      initialValue: _action,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: loc.t('action'),
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        DropdownMenuItem<String?>(
          value: null,
          child: Text(loc.t('auditAllActions')),
        ),
        for (final action in AuditLogService.actionCatalog)
          DropdownMenuItem<String?>(
            value: action,
            child: Text(
              loc.t('auditAction.$action'),
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (value) {
        setState(() => _action = value);
        _filtersChanged();
      },
    );
    final actorFilter = DropdownButtonFormField<String?>(
      initialValue: _actorValue,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: loc.t('auditFilterActor'),
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        DropdownMenuItem<String?>(
          value: null,
          child: Text(loc.t('auditAllActors')),
        ),
        DropdownMenuItem<String?>(
          value: _systemActorValue,
          child: Text(loc.t('auditSystemActor')),
        ),
        for (final option in _actorOptions)
          DropdownMenuItem<String?>(
            value: option.id,
            child: Text(option.name, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (value) {
        setState(() => _actorValue = value);
        _filtersChanged();
      },
    );
    final dateButtonStyle = OutlinedButton.styleFrom(
      backgroundColor: AppColors.lightEmerald,
      foregroundColor: AppColors.primary,
      side: BorderSide.none,
    );
    final fromButton = OutlinedButton.icon(
      icon: const Icon(Icons.calendar_today_outlined, size: 16),
      label: Text(
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        _fromDay == null
            ? loc.t('auditLogFromDate')
            : '${loc.t('auditLogFromDate')}: '
                  '${AppFormatters.date(_fromDay!)}',
      ),
      style: dateButtonStyle,
      onPressed: () => _pickDate(isFrom: true),
    );
    final toButton = OutlinedButton.icon(
      icon: const Icon(Icons.calendar_today_outlined, size: 16),
      label: Text(
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        _toDay == null
            ? loc.t('auditLogToDate')
            : '${loc.t('auditLogToDate')}: '
                  '${AppFormatters.date(_toDay!)}',
      ),
      style: dateButtonStyle,
      onPressed: () => _pickDate(isFrom: false),
    );
    final hasDates = _fromDay != null || _toDay != null;
    // Labeled, not icon-only: on a phone there is no hover tooltip
    // to explain a bare clear icon.
    final clearDatesButton = TextButton.icon(
      icon: const Icon(Icons.clear, size: 18),
      label: Text(loc.t('clear')),
      onPressed: () {
        setState(() {
          _fromDay = null;
          _toDay = null;
        });
        _filtersChanged();
      },
    );

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: Padding(
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header (C-5 series pattern: emerald icon tile beside
            // the unchanged title/subtitle).
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.article_outlined,
                    size: 24,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        loc.t('auditLog'),
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        loc.t('auditLogSubtitle'),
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
            const SizedBox(height: 16),

            // Coverage notice: the audit trail is a security and
            // management record, NOT a complete transaction history.
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.infoContainer,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.infoContainer),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, size: 18, color: AppColors.info),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      loc.t('auditLogCoverageNotice'),
                      style: TextStyle(fontSize: 12.5, color: AppColors.info),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Filters, grouped in the C-5.13 toolbar card. Wide
            // windows keep the original single row; below ~900 px
            // window width the dropdowns stack so nothing squeezes.
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.border),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth >= 852) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: actionFilter),
                        const SizedBox(width: 12),
                        Expanded(child: actorFilter),
                        const SizedBox(width: 12),
                        fromButton,
                        const SizedBox(width: 8),
                        toButton,
                        if (hasDates) ...[
                          const SizedBox(width: 4),
                          clearDatesButton,
                        ],
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      actionFilter,
                      const SizedBox(height: 12),
                      actorFilter,
                      const SizedBox(height: 12),
                      // C-10: a Wrap, not a Row — the two dated
                      // buttons plus the clear button are wider
                      // than a phone-width card, so they must be
                      // able to flow onto a second line.
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: constraints.maxWidth,
                            ),
                            child: fromButton,
                          ),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: constraints.maxWidth,
                            ),
                            child: toButton,
                          ),
                          if (hasDates) clearDatesButton,
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 8),

            // Filtered total (never the count of loaded rows).
            if (!_loading && !_failed)
              Text(
                loc
                    .t('auditLogEntriesCount')
                    .replaceAll('{count}', '$_totalCount'),
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            const SizedBox(height: 8),

            Expanded(child: _buildBody(loc)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(AppLocalizations loc) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_failed) {
      return LoadErrorState(onRetry: _loadFirstPage);
    }
    if (_entries.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.history, size: 40, color: AppColors.textSecondary),
            const SizedBox(height: 12),
            Text(loc.t('auditLogEmpty'), textAlign: TextAlign.center),
          ],
        ),
      );
    }
    return ListView.builder(
      itemCount: _entries.length + (_hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= _entries.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: _loadingMore
                  ? const CircularProgressIndicator()
                  : OutlinedButton(
                      onPressed: _loadMore,
                      child: Text(loc.t('auditLogLoadMore')),
                    ),
            ),
          );
        }
        return _entryTile(loc, _entries[index]);
      },
    );
  }

  /// Deterministic category icon for an entry (C-5.13,
  /// presentation only): the stored entity type decides first, the
  /// action refines it second (price actions ride on medicine rows
  /// but read as edits). The mapping covers exactly the entity types
  /// the current writers store — medicine, category, supplier,
  /// prescription, purchase_order, database_backup, pharmacy,
  /// patient, batch, user — and falls back to the history glyph.
  IconData _entryIcon(AuditLogEntryView entry) {
    final action = entry.action;
    final entityType = entry.entityType;
    if (entityType == 'database_backup' || action.startsWith('database.')) {
      return Icons.storage_outlined;
    }
    if (action == 'medicine.price_overridden' ||
        action == 'medicine.price_auto_resumed') {
      return Icons.edit_outlined;
    }
    if (entityType == 'medicine') return Icons.medication_outlined;
    if (entityType == 'purchase_order') return Icons.shopping_bag_outlined;
    if (entityType == 'user' || action.startsWith('user.')) {
      return Icons.people_outlined;
    }
    if (entityType == 'pharmacy' || action.startsWith('pharmacy.')) {
      return Icons.settings_outlined;
    }
    if (entityType == 'patient') return Icons.person_outlined;
    if (entityType == 'prescription') return Icons.receipt_long_outlined;
    if (entityType == 'batch' || entityType == 'inventory') {
      return Icons.inventory_2_outlined;
    }
    if (entityType == 'category') return Icons.category_outlined;
    if (entityType == 'supplier') return Icons.local_shipping_outlined;
    return Icons.history_outlined;
  }

  /// The entry timestamp as the reference's pale-green pill. The
  /// text is the identical formatted string the plain timestamp
  /// showed before C-5.13.
  Widget _timestampBadge(String timestamp) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.lightEmerald,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.calendar_month_outlined,
            size: 13,
            color: AppColors.primary,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              timestamp,
              maxLines: 2,
              style: const TextStyle(
                color: AppColors.deepEmerald,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _entryTile(AppLocalizations loc, AuditLogEntryView entry) {
    final timestamp = AppFormatters.dateTime(
      DateTime.fromMillisecondsSinceEpoch(entry.timestampMs),
    );
    final actorName = entry.actorName ?? loc.t('auditSystemActor');
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: AppColors.lightEmerald,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                _entryIcon(entry),
                size: 22,
                color: AppColors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final title = Text(
                    _actionLabel(loc, entry),
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14.5,
                    ),
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (constraints.maxWidth >= 640)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: title),
                            const SizedBox(width: 8),
                            _timestampBadge(timestamp),
                          ],
                        )
                      else ...[
                        title,
                        const SizedBox(height: 6),
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: _timestampBadge(timestamp),
                        ),
                      ],
                      const SizedBox(height: 4),
                      Text(
                        '${loc.t('auditFilterActor')}: $actorName',
                        style: const TextStyle(fontSize: 13),
                      ),
                      for (final field in entry.summary)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            '${loc.t(field.labelKey)}: ${field.value}',
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      const SizedBox(height: 4),
                      Text(
                        '${entry.action} · ${entry.entityType}',
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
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
}
