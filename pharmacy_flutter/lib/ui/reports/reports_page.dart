import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/pharmacy_time.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../../data/daos/purchase_dao.dart';
import '../../data/daos/report_dao.dart';
import '../../data/daos/sale_dao.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../dashboard/widgets/dashboard_panel.dart';
import '../dashboard/widgets/doughnut_chart.dart';
import '../dashboard/widgets/grouped_bar_chart.dart';
import '../dashboard/widgets/kpi_card.dart';
import '../shared/error_messages.dart';
import '../shared/load_error_state.dart';
import '../shared/status_badge.dart';
import '../shared/status_presentation.dart';
import 'export_saver.dart';
import 'widgets/trend_line_chart.dart';

class ReportsPage extends ConsumerStatefulWidget {
  const ReportsPage({super.key});

  @override
  ConsumerState<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends ConsumerState<ReportsPage> {
  int _selectedFilterDays = 30; // 0: today, 7: last 7 days, 30: last 30 days

  /// Dropdown value selecting the custom range (Phase E7, B-3).
  static const int _customFilterValue = -2;

  /// Custom-range picks (device-local calendar days straight from
  /// the date pickers) and the APPLIED bounds derived from them.
  /// Picking alone never queries: only [_applyCustomRange] converts
  /// the picks into applied bounds, so an invalid pair (end before
  /// start) leaves the stored future — and every figure on the
  /// page — untouched, with a localized error shown instead.
  DateTime? _customStartDay;
  DateTime? _customEndDay;
  ({int startMs, int endMs})? _appliedCustomRange;
  bool _customRangeInvalid = false;

  /// Watchlist sub-tab (C-5.9): 0 = Low Stock, 1 = Near Expiry.
  /// Page-local presentation state only — both lists come from the
  /// same stored snapshot future as before.
  int _watchlistTab = 0;

  /// Purchase vs Sales chart selection (tooltip), C-5.9.
  int? _pvsSelectedIndex;

  /// The page's report queries as ONE stored future (Phase E4,
  /// findings B-1 / F-6). It is created lazily for the current
  /// (pharmacy, filter) pair and reused across rebuilds — building it
  /// inside `build()` refired all queries on every rebuild —
  /// and is dropped by [_reload] (Retry, or a filter change via the
  /// key) so a retry always executes a genuinely new query.
  Future<List<dynamic>>? _dataFuture;
  String? _dataFutureKey;

  Future<List<dynamic>> _futureFor(
    String pharmacyId,
    IReportDao reportDao,
    ISaleDao saleDao,
  ) {
    final filterKey = _selectedFilterDays == _customFilterValue
        ? 'custom|${_appliedCustomRange?.startMs}|${_appliedCustomRange?.endMs}'
        : '$_selectedFilterDays';
    final key = '$pharmacyId|$filterKey';
    if (_dataFuture == null || _dataFutureKey != key) {
      _dataFutureKey = key;
      _dataFuture = Future.wait([
        reportDao.getFinancialSummary(
          pharmacyId,
          startDate: _range.start,
          endDate: _range.end,
        ),
        reportDao.getTopSellingMedicines(
          pharmacyId,
          startDate: _range.start,
          endDate: _range.end,
        ),
        // Export population definition (Phase E2, finding B-2): the
        // detail rows fed to the Excel export are COMPLETED sales
        // only — the same population ReportDao's summary and
        // top-selling figures are computed over — so the workbook's
        // sheets reconcile.
        saleDao.getAll(
          pharmacyId,
          startDate: _range.start,
          endDate: _range.end,
          status: SaleStatus.completed,
        ),
        // Payment-method breakdown over the SAME bounds and the
        // SAME completed population (Phase E7, finding B-4): the
        // DAO reads payments of completed sales with completed
        // payment rows only.
        reportDao.getPaymentMethodSummaries(
          pharmacyId,
          startDate: _range.start,
          endDate: _range.end,
        ),
        // Previous equivalent period (C-5.9): the SAME summary
        // query over the shifted bounds, feeding only the KPI
        // comparison lines. Null for the all-time filter, which has
        // no previous period. Appended LAST so indices 0-3 — the
        // export population — never move.
        _previousSummary(pharmacyId, reportDao),
      ]);
    }
    return _dataFuture!;
  }

  void _reload() {
    setState(() {
      _dataFuture = null;
      _trendFuture = null;
    });
  }

  /// The current-state stock/expiry snapshot as a second stored
  /// future (Phase E7, findings B-5/C-8). Deliberately NOT keyed by
  /// the date filter: stock is a snapshot of now, never a period —
  /// the page labels it as such. Also awaited by the Excel export so
  /// the workbook's stock/expiry sheets are the same read the page
  /// displays (no duplicate query: the stored future is shared).
  Future<List<dynamic>>? _snapshotFuture;
  String? _snapshotKey;

  Future<List<dynamic>> _snapshotFor(String pharmacyId, IReportDao dao) {
    if (_snapshotFuture == null || _snapshotKey != pharmacyId) {
      _snapshotKey = pharmacyId;
      _snapshotFuture = Future.wait([
        dao.getStockReport(pharmacyId),
        dao.getExpiryReport(pharmacyId),
        dao.getExpiredStockValue(pharmacyId),
      ]);
    }
    return _snapshotFuture!;
  }

  void _reloadSnapshot() {
    setState(() {
      _snapshotFuture = null;
    });
  }

  /// The Sales & Profit Trend / Purchase vs Sales data as a third
  /// stored future (C-5.9), keyed exactly like [_dataFuture] plus a
  /// suffix: per-bucket summaries from the SAME
  /// [IReportDao.getFinancialSummary] (no new data-layer queries)
  /// plus one purchase-order load. Created lazily by the chart
  /// sections inside the period future's success branch, so a failed
  /// period load never creates it — the page still shows exactly one
  /// error state.
  Future<List<ReportTrendPoint>>? _trendFuture;
  String? _trendFutureKey;

  Future<List<ReportTrendPoint>> _trendFutureFor(
    String pharmacyId,
    IReportDao reportDao,
    IPurchaseDao purchaseDao,
  ) {
    final filterKey = _selectedFilterDays == _customFilterValue
        ? 'custom|${_appliedCustomRange?.startMs}|${_appliedCustomRange?.endMs}'
        : '$_selectedFilterDays';
    final key = '$pharmacyId|$filterKey|trend';
    if (_trendFuture == null || _trendFutureKey != key) {
      _trendFutureKey = key;
      _trendFuture = loadReportTrend(
        reportDao: reportDao,
        purchaseDao: purchaseDao,
        pharmacyId: pharmacyId,
        rangeStart: _range.start,
        rangeEnd: _range.end,
      );
    }
    return _trendFuture!;
  }

  void _reloadTrend() {
    setState(() {
      _trendFuture = null;
    });
  }

  /// Picked calendar days -> half-open pharmacy-local ms bounds,
  /// through [PharmacyTime.dayRangeMs] — the same conversion the
  /// audit viewer uses for picked days (Phase E5), so a picked day
  /// means the whole pharmacy-local calendar day wherever the app
  /// asks for one.
  ({int startMs, int endMs}) _customBounds(
    DateTime startDay,
    DateTime endDay,
  ) => (
    startMs: PharmacyTime.dayRangeMs(startDay).startMs,
    endMs: PharmacyTime.dayRangeMs(endDay).endMs,
  );

  void _initCustomIfNeeded() {
    if (_customStartDay != null) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    _customStartDay = today.subtract(const Duration(days: 6));
    _customEndDay = today;
    _appliedCustomRange = _customBounds(_customStartDay!, _customEndDay!);
  }

  Future<void> _pickCustomDay({required bool isStart}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate:
          (isStart ? _customStartDay : _customEndDay) ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _customStartDay = picked;
      } else {
        _customEndDay = picked;
      }
      _customRangeInvalid = false;
    });
  }

  void _applyCustomRange() {
    final start = _customStartDay;
    final end = _customEndDay;
    if (start == null || end == null) return;
    if (end.isBefore(start)) {
      // Invalid selections run NO query: the applied bounds stay as
      // they were and the localized error is shown (Phase E7, B-3).
      setState(() => _customRangeInvalid = true);
      return;
    }
    setState(() {
      _customRangeInvalid = false;
      _appliedCustomRange = _customBounds(start, end);
    });
  }

  /// The selected range as inclusive instants, computed on
  /// pharmacy-local calendar days (Completion Phase B). This
  /// deliberately replaces the previous rolling 24-hour windows:
  /// "today" is the pharmacy's current calendar day, "last 7/30
  /// days" are that many whole pharmacy calendar days ending today,
  /// "custom" is the applied pair of picked pharmacy calendar days
  /// (Phase E7), and "all time" is unbounded. The DAO end bounds are
  /// inclusive, hence the -1 ms on the half-open range ends.
  ({DateTime? start, DateTime? end}) get _range {
    final ({int startMs, int endMs}) range;
    if (_selectedFilterDays == _customFilterValue) {
      final applied = _appliedCustomRange;
      if (applied == null) return (start: null, end: null);
      range = applied;
    } else if (_selectedFilterDays == 0) {
      range = PharmacyTime.todayRangeMs();
    } else if (_selectedFilterDays > 0) {
      range = PharmacyTime.daysRangeMs(_selectedFilterDays);
    } else {
      return (start: null, end: null);
    }
    return (
      start: DateTime.fromMillisecondsSinceEpoch(range.startMs),
      end: DateTime.fromMillisecondsSinceEpoch(range.endMs - 1),
    );
  }

  /// The previous equivalent period (C-5.9): the same number of
  /// whole pharmacy-local calendar days immediately before the
  /// current range. Day bounds are built through
  /// [PharmacyTime.dayRangeMs], so the shifted bounds are real
  /// pharmacy midnights, never `instant ± N×24h`. Null for the
  /// all-time filter (unbounded — no previous period exists).
  ({DateTime? start, DateTime? end}) get _previousRange {
    final current = _range;
    if (current.start == null || current.end == null) {
      return (start: null, end: null);
    }
    final location = PharmacyTime.location;
    final s = PharmacyTime.toLocal(current.start!);
    final e = PharmacyTime.toLocal(current.end!);
    final days =
        DateTime.utc(
          e.year,
          e.month,
          e.day,
        ).difference(DateTime.utc(s.year, s.month, s.day)).inDays +
        1;
    final prevStartDay = tz.TZDateTime(location, s.year, s.month, s.day - days);
    final prevEndDay = tz.TZDateTime(location, s.year, s.month, s.day - 1);
    return (
      start: DateTime.fromMillisecondsSinceEpoch(
        PharmacyTime.dayRangeMs(prevStartDay).startMs,
      ),
      end: DateTime.fromMillisecondsSinceEpoch(
        PharmacyTime.dayRangeMs(prevEndDay).endMs - 1,
      ),
    );
  }

  /// The previous period's financial summary (C-5.9), or null when
  /// the current filter has no previous period (all time).
  Future<SalesFinancialSummary?> _previousSummary(
    String pharmacyId,
    IReportDao reportDao,
  ) {
    final previous = _previousRange;
    if (previous.start == null || previous.end == null) {
      return Future.value(null);
    }
    return reportDao.getFinancialSummary(
      pharmacyId,
      startDate: previous.start,
      endDate: previous.end,
    );
  }

  Future<void> _exportToExcel(
    SalesFinancialSummary summary,
    List<TopSellingMedicine> topSelling,
    List<SaleWithDetails> sales,
    List<PaymentMethodSummary> paymentSummaries,
    String pharmacyId,
    IReportDao reportDao,
  ) async {
    try {
      final exportService = ref.read(exportServiceProvider);
      final requestedById = ref.read(authStateProvider).currentUser?.id ?? '';
      final loc = AppLocalizations.of(context);
      // The stock/expiry sheets carry the SAME snapshot the page
      // displays: awaiting the stored snapshot future reuses the
      // page's read instead of issuing a second one. If that read
      // failed, the export fails honestly with the localized error
      // below rather than emitting a partial workbook.
      final snapshot = await _snapshotFor(pharmacyId, reportDao);
      final bytes = await exportService.generateSalesReportExcel(
        summary: summary,
        topSelling: topSelling,
        sales: sales,
        requestedById: requestedById,
        loc: loc,
        paymentSummaries: paymentSummaries,
        stockRows: snapshot[0] as List<StockReportRow>,
        expiryRows: snapshot[1] as List<ExpiryReportRow>,
        expiredStockValue: snapshot[2] as double,
      );

      final fileName =
          'Sales_Report_${DateTime.now().millisecondsSinceEpoch}.xlsx';
      final filePath = await saveExportFile(
        fileName,
        bytes,
        mimeType:
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${AppLocalizations.of(context).t('exportSuccess')} $filePath',
            ),
            backgroundColor: AppColors.primary,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              localizedErrorMessage(AppLocalizations.of(context), e),
            ),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  /// Header Export action (C-5.9): awaits the SAME stored period
  /// future the sections render and hands its results to
  /// [_exportToExcel] with the exact same arguments the in-body
  /// button used — no second query, no changed semantics. A failed
  /// load surfaces the same localized error snackbar.
  Future<void> _exportFromHeader(
    String pharmacyId,
    IReportDao reportDao,
    ISaleDao saleDao,
  ) async {
    try {
      final results = await _futureFor(pharmacyId, reportDao, saleDao);
      await _exportToExcel(
        results[0] as SalesFinancialSummary,
        results[1] as List<TopSellingMedicine>,
        results[2] as List<SaleWithDetails>,
        results[3] as List<PaymentMethodSummary>,
        pharmacyId,
        reportDao,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              localizedErrorMessage(AppLocalizations.of(context), e),
            ),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  /// KPI comparison line (C-5.9), following the C-5.1 dashboard
  /// rules: a percentage change of [current] against [previous] —
  /// or, with [points], the plain difference (the gross margin is a
  /// percentage, so its change is measured in percentage points).
  /// Returns null when the previous base is 0 and the current value
  /// is not: no honest percentage exists, so the line is omitted
  /// (the card keeps its fixed-height slot). Zero on both sides
  /// shows a flat 0.0 line.
  ({String text, bool positive})? _periodComparison(
    double current,
    double previous,
    AppLocalizations loc, {
    bool points = false,
  }) {
    if (previous == 0) {
      if (current != 0) return null;
      return (
        text: '${points ? '0.0 pp' : '0.0%'} ${loc.t('vsPreviousPeriod')}',
        positive: true,
      );
    }
    final value = points
        ? current - previous
        : (current - previous) / previous.abs() * 100;
    final sign = value > 0 ? '+' : '';
    final arrow = value > 0 ? '↑ ' : (value < 0 ? '↓ ' : '');
    final formatted = points
        ? '$sign${value.toStringAsFixed(1)} pp'
        : '$sign${value.toStringAsFixed(1)}%';
    return (
      text: '$arrow$formatted ${loc.t('vsPreviousPeriod')}',
      positive: value >= 0,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final authState = ref.watch(authStateProvider);
    final pharmacyId = authState.currentPharmacy?.id ?? '';
    final reportDao = ref.watch(reportDaoProvider);
    final saleDao = ref.watch(saleDaoProvider);
    final purchaseDao = ref.watch(purchaseDaoProvider);
    final loc = AppLocalizations.of(context);

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: SingleChildScrollView(
        // Phone widths reclaim 16dp of horizontal room; wider
        // layouts keep the established 24dp page padding.
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header (C-5.9): emerald icon tile + title/subtitle;
            // the existing filter selector and the Export action at
            // the end. On narrow widths the controls wrap to their
            // own row so nothing overlaps or clips.
            LayoutBuilder(
              builder: (context, constraints) {
                final titleBlock = Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.bar_chart_outlined,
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
                            loc.t('reports'),
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            loc.t('reportsSubtitle'),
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
                final controls = Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    // Filter Dropdown — the existing selector, with
                    // its values, labels and onChanged unchanged.
                    DropdownButton<int>(
                      value: _selectedFilterDays,
                      items: [
                        DropdownMenuItem(
                          value: 0,
                          child: Text(loc.t('filterToday')),
                        ),
                        DropdownMenuItem(
                          value: 7,
                          child: Text(loc.t('filter7Days')),
                        ),
                        DropdownMenuItem(
                          value: 30,
                          child: Text(loc.t('filter30Days')),
                        ),
                        DropdownMenuItem(
                          value: -1,
                          child: Text(loc.t('filterAllTime')),
                        ),
                        DropdownMenuItem(
                          value: _customFilterValue,
                          child: Text(loc.t('filterCustom')),
                        ),
                      ],
                      onChanged: (v) {
                        if (v == null) return;
                        setState(() {
                          _selectedFilterDays = v;
                          if (v == _customFilterValue) {
                            _initCustomIfNeeded();
                          }
                        });
                      },
                    ),
                    ElevatedButton.icon(
                      icon: const Icon(Icons.download, size: 18),
                      label: Text(loc.t('exportExcel')),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () =>
                          _exportFromHeader(pharmacyId, reportDao, saleDao),
                    ),
                  ],
                );
                if (constraints.maxWidth < 1000) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      titleBlock,
                      const SizedBox(height: 12),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: controls,
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: titleBlock),
                    const SizedBox(width: 12),
                    controls,
                  ],
                );
              },
            ),

            // Custom range pickers (Phase E7, finding B-3): shown
            // only for the Custom filter. Picking fills the fields;
            // Apply validates and commits the bounds — nothing is
            // queried before that.
            if (_selectedFilterDays == _customFilterValue) ...[
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.calendar_today_outlined, size: 16),
                    label: Text(
                      _customStartDay == null
                          ? loc.t('startDate')
                          : '${loc.t('startDate')}: '
                                '${AppFormatters.date(_customStartDay!)}',
                    ),
                    onPressed: () => _pickCustomDay(isStart: true),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.calendar_today_outlined, size: 16),
                    label: Text(
                      _customEndDay == null
                          ? loc.t('endDate')
                          : '${loc.t('endDate')}: '
                                '${AppFormatters.date(_customEndDay!)}',
                    ),
                    onPressed: () => _pickCustomDay(isStart: false),
                  ),
                  ElevatedButton(
                    onPressed: _applyCustomRange,
                    child: Text(loc.t('apply')),
                  ),
                ],
              ),
              if (_customRangeInvalid)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    loc.t('invalidDateRange'),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
            ],
            const SizedBox(height: 24),

            // Period sections (C-5.9 composition over the Phase E4
            // stored future): KPI cards, trend + payments, top
            // selling + purchase vs sales, recent transactions.
            FutureBuilder<List<dynamic>>(
              future: _futureFor(pharmacyId, reportDao, saleDao),
              builder: (context, AsyncSnapshot<List<dynamic>> snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(32),
                      child: CircularProgressIndicator(),
                    ),
                  );
                }

                // Phase E4 (finding B-1): a failed query is an error
                // state with a working Retry — never a crash from
                // force-unwrapping a null snapshot, and never
                // zero-valued figures presented as results.
                if (snap.hasError) {
                  return Padding(
                    padding: const EdgeInsets.all(32),
                    child: LoadErrorState(onRetry: _reload),
                  );
                }

                final results = snap.data!;
                final summary = results[0] as SalesFinancialSummary;
                final topSelling = results[1] as List<TopSellingMedicine>;
                final sales = results[2] as List<SaleWithDetails>;
                final paymentSummaries =
                    results[3] as List<PaymentMethodSummary>;
                final previous = results[4] as SalesFinancialSummary?;

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _kpiRow(summary, previous, loc),
                    const SizedBox(height: 24),
                    _pair(
                      flexA: 3,
                      flexB: 2,
                      a: _trendPanel(pharmacyId, reportDao, purchaseDao, loc),
                      b: _paymentPanel(paymentSummaries, loc),
                    ),
                    const SizedBox(height: 24),
                    _pair(
                      flexA: 2,
                      flexB: 3,
                      a: _topSellingPanel(topSelling, loc),
                      b: _purchaseVsSalesPanel(
                        pharmacyId,
                        reportDao,
                        purchaseDao,
                        loc,
                      ),
                    ),
                    const SizedBox(height: 24),
                    _transactionsPanel(sales, loc),
                  ],
                );
              },
            ),

            // Stock & expiry snapshot (Phase E7, findings B-5/C-8):
            // current state, NOT date-ranged — its own stored future
            // and E4 error pattern, independent of the sales queries
            // above so one failing read never blanks the other.
            const SizedBox(height: 24),
            FutureBuilder<List<dynamic>>(
              future: _snapshotFor(pharmacyId, reportDao),
              builder: (context, AsyncSnapshot<List<dynamic>> snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(32),
                      child: CircularProgressIndicator(),
                    ),
                  );
                }
                if (snap.hasError) {
                  return Padding(
                    padding: const EdgeInsets.all(32),
                    child: LoadErrorState(onRetry: _reloadSnapshot),
                  );
                }
                final stockRows = snap.data![0] as List<StockReportRow>;
                final expiryRows = snap.data![1] as List<ExpiryReportRow>;
                final expiredValue = snap.data![2] as double;

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      loc.t('stockReport'),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      loc.t('currentStockSnapshot'),
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 12),
                    _pair(
                      flexA: 2,
                      flexB: 3,
                      a: _healthPanel(stockRows, expiryRows, expiredValue, loc),
                      b: _watchlistPanel(stockRows, expiryRows, loc),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Two-panel row (C-5.9): side by side at wide widths, stacked
  /// below 1000 px of available width.
  Widget _pair({
    required int flexA,
    required int flexB,
    required Widget a,
    required Widget b,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 1000) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: flexA, child: a),
              const SizedBox(width: 20),
              Expanded(flex: flexB, child: b),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [a, const SizedBox(height: 20), b],
        );
      },
    );
  }

  /// The four financial KPI cards (C-5.9): the SAME summary fields
  /// the page has always shown — net sales, actual COGS, gross
  /// profit, gross margin — on the C-5.1 pastel cards, with a
  /// previous-period comparison line when a previous period exists.
  Widget _kpiRow(
    SalesFinancialSummary summary,
    SalesFinancialSummary? previous,
    AppLocalizations loc,
  ) {
    final revenueCmp = previous == null
        ? null
        : _periodComparison(summary.netSales, previous.netSales, loc);
    final cogsCmp = previous == null
        ? null
        : _periodComparison(summary.totalCogs, previous.totalCogs, loc);
    final profitCmp = previous == null
        ? null
        : _periodComparison(summary.grossProfit, previous.grossProfit, loc);
    final marginCmp = previous == null
        ? null
        : _periodComparison(
            summary.grossMarginPercentage,
            previous.grossMarginPercentage,
            loc,
            points: true,
          );
    final cards = [
      KpiCard(
        label: loc.t('netSales'),
        value: AppFormatters.currency(summary.netSales),
        icon: Icons.trending_up,
        background: AppColors.kpiGreen,
        comparisonText: revenueCmp?.text,
        comparisonPositive: revenueCmp?.positive ?? true,
      ),
      KpiCard(
        label: loc.t('cogs'),
        value: AppFormatters.currency(summary.totalCogs),
        icon: Icons.layers_outlined,
        background: AppColors.kpiYellow,
        comparisonText: cogsCmp?.text,
        comparisonPositive: cogsCmp?.positive ?? true,
      ),
      KpiCard(
        label: loc.t('grossProfit'),
        value: AppFormatters.currency(summary.grossProfit),
        icon: Icons.payments_outlined,
        background: AppColors.kpiBlue,
        comparisonText: profitCmp?.text,
        comparisonPositive: profitCmp?.positive ?? true,
      ),
      KpiCard(
        label: loc.t('profitMargin'),
        value: '${summary.grossMarginPercentage.toStringAsFixed(1)}%',
        icon: Icons.percent,
        background: AppColors.kpiPurple,
        comparisonText: marginCmp?.text,
        comparisonPositive: marginCmp?.positive ?? true,
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final cols = width >= 1100 ? 4 : (width >= 560 ? 2 : 1);
        final rows = <Widget>[];
        for (var i = 0; i < cards.length; i += cols) {
          final slice = cards.sublist(i, math.min(i + cols, cards.length));
          rows.add(
            Row(
              children: [
                for (var j = 0; j < slice.length; j++) ...[
                  if (j > 0) const SizedBox(width: 16),
                  Expanded(child: slice[j]),
                ],
                for (var j = slice.length; j < cols; j++) ...[
                  const SizedBox(width: 16),
                  const Expanded(child: SizedBox()),
                ],
              ],
            ),
          );
          if (i + cols < cards.length) rows.add(const SizedBox(height: 16));
        }
        return Column(children: rows);
      },
    );
  }

  /// Sales & Profit Trend panel (C-5.9): per-bucket revenue and
  /// gross profit from the trend future — every bucket computed by
  /// the DAO's own summary, so the line can never disagree with the
  /// KPI cards' definitions.
  Widget _trendPanel(
    String pharmacyId,
    IReportDao reportDao,
    IPurchaseDao purchaseDao,
    AppLocalizations loc,
  ) {
    return DashboardPanel(
      title: loc.t('salesProfitTrend'),
      trailing: _chartLegend([
        (AppColors.primary, loc.t('revenue')),
        (AppColors.chartGreen, loc.t('grossProfit')),
      ]),
      child: FutureBuilder<List<ReportTrendPoint>>(
        future: _trendFutureFor(pharmacyId, reportDao, purchaseDao),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const SizedBox(
              height: 220,
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (snap.hasError) {
            return LoadErrorState(onRetry: _reloadTrend);
          }
          final points = snap.data!;
          final hasData = points.any((p) => p.revenue != 0 || p.profit != 0);
          if (!hasData) {
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Center(child: Text(loc.t('noData'))),
            );
          }
          return TrendLineChart(
            points: points
                .map(
                  (p) => TrendLinePoint(
                    label: p.label,
                    revenue: p.revenue,
                    profit: p.profit,
                  ),
                )
                .toList(),
          );
        },
      ),
    );
  }

  /// Purchase vs Sales panel (C-5.9): the trend buckets' net sales
  /// against purchase-order totals (the stored `totalAmount` the
  /// Purchases module itself displays — NOT COGS, which is the
  /// batch-cost figure on the KPI card).
  Widget _purchaseVsSalesPanel(
    String pharmacyId,
    IReportDao reportDao,
    IPurchaseDao purchaseDao,
    AppLocalizations loc,
  ) {
    return DashboardPanel(
      title: loc.t('purchaseVsSales'),
      trailing: _chartLegend([
        (AppColors.chartGreen, loc.t('revenue')),
        (AppColors.info, loc.t('purchasesAmount')),
      ]),
      child: FutureBuilder<List<ReportTrendPoint>>(
        future: _trendFutureFor(pharmacyId, reportDao, purchaseDao),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const SizedBox(
              height: 220,
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (snap.hasError) {
            return LoadErrorState(onRetry: _reloadTrend);
          }
          final points = snap.data!;
          final hasData = points.any((p) => p.revenue != 0 || p.purchases != 0);
          if (!hasData) {
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Center(child: Text(loc.t('noData'))),
            );
          }
          return GroupedBarChart(
            currentValues: points.map((p) => p.revenue).toList(),
            previousValues: points.map((p) => p.purchases).toList(),
            labels: points.map((p) => p.label).toList(),
            currentLabel: loc.t('revenue'),
            previousLabel: loc.t('purchasesAmount'),
            formatValue: AppFormatters.currency,
            selectedIndex: _pvsSelectedIndex,
            onSelect: (i) => setState(() => _pvsSelectedIndex = i),
            previousColor: AppColors.info,
          );
        },
      ),
    );
  }

  /// Payment Methods panel (C-5.9): the Phase E7 breakdown as a
  /// doughnut. The centre total is the sum of the SAME summaries the
  /// legend lists — by the E7 invariant that sum equals the period's
  /// net sales, so centre, legend and KPI card always agree.
  Widget _paymentPanel(
    List<PaymentMethodSummary> paymentSummaries,
    AppLocalizations loc,
  ) {
    final total = paymentSummaries.fold<double>(
      0,
      (sum, p) => sum + p.totalAmount,
    );
    final active = paymentSummaries.where((p) => p.totalAmount > 0).toList();
    if (paymentSummaries.isEmpty || total <= 0 || active.isEmpty) {
      return DashboardPanel(
        title: loc.t('paymentMethods'),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Center(child: Text(loc.t('noData'))),
        ),
      );
    }
    final doughnut = SizedBox(
      width: 150,
      height: 150,
      child: Stack(
        alignment: Alignment.center,
        children: [
          DoughnutChart(
            segments: active
                .map(
                  (p) => DoughnutSegment(
                    value: p.totalAmount,
                    color: _paymentMethodColor(p.method),
                  ),
                )
                .toList(),
            size: 150,
            strokeWidth: 22,
          ),
          SizedBox(
            width: 96,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    AppFormatters.currency(total),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  loc.t('totalSales'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 10,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    final legend = Column(
      children: active.map((p) {
        final pct = p.totalAmount / total * 100;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: _paymentMethodColor(p.method),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      loc.t(p.method.localizationKey),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      '${p.transactionCount} '
                      '${loc.t('transactions')}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    AppFormatters.currency(p.totalAmount),
                    maxLines: 1,
                    softWrap: false,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 48,
                child: Text(
                  '${pct.toStringAsFixed(1)}%',
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
    return DashboardPanel(
      title: loc.t('paymentMethods'),
      // Phone widths: the 150dp doughnut beside the legend leaves
      // the legend ~110dp, squeezing method/amount/percentage
      // together, so stack the legend under a centred doughnut.
      // Wider panels keep the side-by-side layout.
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 440) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(child: doughnut),
                const SizedBox(height: 12),
                legend,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              doughnut,
              const SizedBox(width: 16),
              Expanded(child: legend),
            ],
          );
        },
      ),
    );
  }

  /// Top Selling panel (C-5.9): the DAO's ranking (unchanged call,
  /// unchanged limit) as horizontal quantity bars.
  Widget _topSellingPanel(
    List<TopSellingMedicine> topSelling,
    AppLocalizations loc,
  ) {
    final maxQty = topSelling.fold<double>(
      0,
      (m, item) => math.max(m, item.totalQuantity),
    );
    return DashboardPanel(
      title: loc.t('topSellingMedicines'),
      child: topSelling.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(20),
              child: Center(child: Text(loc.t('noData'))),
            )
          : Column(
              children: topSelling.map((item) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: Text(
                          item.medicineName,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 3,
                        child: Container(
                          height: 14,
                          decoration: BoxDecoration(
                            color: AppColors.background,
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: FractionallySizedBox(
                            alignment: AlignmentDirectional.centerStart,
                            widthFactor: maxQty > 0
                                ? (item.totalQuantity / maxQty).clamp(0.0, 1.0)
                                : 0,
                            child: Container(
                              decoration: BoxDecoration(
                                color: AppColors.chartGreen,
                                borderRadius: BorderRadius.circular(7),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 44,
                        child: Text(
                          AppFormatters.quantity(item.totalQuantity),
                          textAlign: TextAlign.end,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
    );
  }

  /// Recent Transactions panel (C-5.9): the SAME completed-only
  /// sales list the Excel detail sheet exports (Phase E7, finding
  /// B-5) — one fetch, one population, so screen and workbook can
  /// never disagree. The full list is rendered, as before; the DAO
  /// returns it most-recent-first. (No "view all" link: the app has
  /// no transaction-history destination — the POS is a register.)
  Widget _transactionsPanel(List<SaleWithDetails> sales, AppLocalizations loc) {
    // The selected period's label, for the empty state: the
    // Purchase vs Sales chart above this panel can legitimately
    // show a tall PURCHASES bar in a period with no completed
    // sales, so a bare "No transactions yet." read as a
    // contradiction. Naming the period scopes the empty state to
    // completed sales in the selected range (the same population
    // and bounds as the summary/trend queries).
    final periodLabel = switch (_selectedFilterDays) {
      0 => loc.t('filterToday'),
      7 => loc.t('filter7Days'),
      30 => loc.t('filter30Days'),
      _customFilterValue => loc.t('filterCustom'),
      _ => loc.t('filterAllTime'),
    };
    return DashboardPanel(
      title: loc.t('transactions'),
      child: sales.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(20),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(loc.t('noTransactions'), textAlign: TextAlign.center),
                    const SizedBox(height: 4),
                    Text(
                      periodLabel,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                // Phone widths: card rows (invoice + total, date +
                // cashier, payment + status) instead of a
                // horizontally scrolling 600px table whose total
                // and status columns sat off-screen. At 600 px and
                // above the aligned table renders exactly as
                // before.
                if (constraints.maxWidth < 600) {
                  return Column(
                    children: [
                      for (var i = 0; i < sales.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _TransactionCardRow(
                          loc: loc,
                          invoice: sales[i].sale.invoiceNumber,
                          date: AppFormatters.dateTime(
                            msToDateTime(sales[i].sale.saleDate),
                          ),
                          cashier: sales[i].soldBy?.name ?? '-',
                          payment: _paymentLabel(sales[i], loc),
                          paymentReference: _paymentReferenceLabel(
                            sales[i],
                            loc,
                          ),
                          status: saleStatusPresentation(
                            sales[i].sale.status,
                            loc,
                          ),
                          total: AppFormatters.currency(
                            ScaledValueConverter.storageToMoney(
                              sales[i].sale.total,
                            ),
                          ),
                          onTap: () => _showInvoiceDetails(sales[i], loc),
                        ),
                      ],
                    ],
                  );
                }
                final tableWidth = math.max(constraints.maxWidth, 600.0);
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: tableWidth,
                    child: Column(
                      children: [
                        _TransactionHeader(loc: loc),
                        const Divider(height: 1),
                        ListView.separated(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: sales.length,
                          separatorBuilder: (context, index) =>
                              const Divider(height: 1),
                          itemBuilder: (context, i) {
                            final s = sales[i];
                            return _TransactionRow(
                              invoice: s.sale.invoiceNumber,
                              date: AppFormatters.dateTime(
                                msToDateTime(s.sale.saleDate),
                              ),
                              cashier: s.soldBy?.name ?? '-',
                              payment: _paymentLabel(s, loc),
                              paymentReference: _paymentReferenceLabel(s, loc),
                              status: saleStatusPresentation(
                                s.sale.status,
                                loc,
                              ),
                              total: AppFormatters.currency(
                                ScaledValueConverter.storageToMoney(
                                  s.sale.total,
                                ),
                              ),
                              onTap: () => _showInvoiceDetails(s, loc),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }

  /// Inventory Health panel (C-5.9): the expiry report's exhaustive
  /// classification partition — every in-stock batch is healthy,
  /// expiring soon, or expired under [PharmacyTime.classifyExpiry] —
  /// as a doughnut of summed quantities, with the expired stock
  /// VALUE (capital tied up in expired batches) kept as a labeled
  /// line below. The expiry report only carries batches with
  /// quantity on hand, so medicines with no stock contribute
  /// nothing: when medicines exist but the partition total is 0
  /// the panel shows the honest zero legend (a zero-stock medicine
  /// still appears in the watchlist below), and "No data
  /// available" is reserved for a pharmacy with no medicines and
  /// no in-stock batches at all.
  Widget _healthPanel(
    List<StockReportRow> stockRows,
    List<ExpiryReportRow> expiryRows,
    double expiredValue,
    AppLocalizations loc,
  ) {
    var safe = 0.0;
    var soon = 0.0;
    var expired = 0.0;
    for (final row in expiryRows) {
      switch (row.classification) {
        case BatchExpiryClass.healthy:
          safe += row.quantity;
        case BatchExpiryClass.expiringSoon:
          soon += row.quantity;
        case BatchExpiryClass.expired:
          expired += row.quantity;
      }
    }
    final total = safe + soon + expired;
    Widget legendRow(Color color, String label, double qty) {
      final pct = total > 0 ? qty / total * 100 : 0.0;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
            Text(
              AppFormatters.quantity(qty),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 52,
              child: Text(
                '(${pct.toStringAsFixed(1)}%)',
                textAlign: TextAlign.end,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textMuted,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final doughnut = SizedBox(
      width: 140,
      height: 140,
      child: Stack(
        alignment: Alignment.center,
        children: [
          DoughnutChart(
            segments: [
              if (safe > 0)
                DoughnutSegment(value: safe, color: AppColors.success),
              if (soon > 0)
                DoughnutSegment(value: soon, color: AppColors.warning),
              if (expired > 0)
                DoughnutSegment(value: expired, color: AppColors.error),
            ],
            size: 140,
            strokeWidth: 20,
          ),
          SizedBox(
            width: 88,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    AppFormatters.quantity(total),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  loc.t('totalItems'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 10,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    final legend = Column(
      children: [
        legendRow(AppColors.success, loc.t('safeStock'), safe),
        legendRow(AppColors.warning, loc.t('expiryStatusSoon'), soon),
        legendRow(AppColors.error, loc.t('expiryStatusExpired'), expired),
      ],
    );

    return DashboardPanel(
      title: loc.t('inventoryHealth'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (total <= 0 && stockRows.isEmpty)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Center(child: Text(loc.t('noData'))),
            )
          else
            // Phone widths: stack the legend under a centred
            // doughnut instead of squeezing it beside it.
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 440) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(child: doughnut),
                      const SizedBox(height: 12),
                      legend,
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    doughnut,
                    const SizedBox(width: 14),
                    Expanded(child: legend),
                  ],
                );
              },
            ),
          const SizedBox(height: 16),
          const Divider(height: 1),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  loc.t('expiredStockValue'),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    AppFormatters.currency(expiredValue),
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Watchlist panel (C-5.9): two pill sub-tabs over the snapshot.
  /// Low Stock rows are the stock report's per-medicine rows with
  /// the E2 `isLowStock` flag (that dataset has no batch or expiry
  /// fields — none are invented); Near Expiry rows are the expiry
  /// report's expiring-soon batches, with the reorder level joined
  /// from the stock report by medicine id.
  Widget _watchlistPanel(
    List<StockReportRow> stockRows,
    List<ExpiryReportRow> expiryRows,
    AppLocalizations loc,
  ) {
    final lowStock = stockRows.where((r) => r.isLowStock).toList();
    final nearExpiry = expiryRows
        .where((r) => r.classification == BatchExpiryClass.expiringSoon)
        .toList();
    final reorderByMedicine = {
      for (final r in stockRows) r.medicineId: r.reorderLevel,
    };
    return DashboardPanel(
      title: loc.t('watchlist'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _WatchlistPill(
                label: '${loc.t('tabLowStock')} (${lowStock.length})',
                selected: _watchlistTab == 0,
                onTap: () => setState(() => _watchlistTab = 0),
              ),
              _WatchlistPill(
                label: '${loc.t('nearExpiry')} (${nearExpiry.length})',
                selected: _watchlistTab == 1,
                onTap: () => setState(() => _watchlistTab = 1),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_watchlistTab == 0)
            if (lowStock.isEmpty)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Center(child: Text(loc.t('noLowStock'))),
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth < 560) {
                    return Column(
                      children: [
                        for (var i = 0; i < lowStock.length; i++) ...[
                          if (i > 0) const Divider(height: 1),
                          _LowStockCardRow(row: lowStock[i], loc: loc),
                        ],
                      ],
                    );
                  }
                  return Column(
                    children: [
                      _LowStockHeader(loc: loc),
                      const Divider(height: 1),
                      for (final row in lowStock)
                        _LowStockRow(row: row, loc: loc),
                    ],
                  );
                },
              )
          else if (nearExpiry.isEmpty)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Center(child: Text(loc.t('safeNoExpiring'))),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 560) {
                  return Column(
                    children: [
                      for (var i = 0; i < nearExpiry.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _NearExpiryCardRow(
                          row: nearExpiry[i],
                          reorderLevel:
                              reorderByMedicine[nearExpiry[i].medicineId],
                          loc: loc,
                        ),
                      ],
                    ],
                  );
                }
                return Column(
                  children: [
                    _NearExpiryHeader(loc: loc),
                    const Divider(height: 1),
                    for (final row in nearExpiry)
                      _NearExpiryRow(
                        row: row,
                        reorderLevel: reorderByMedicine[row.medicineId],
                        loc: loc,
                      ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  /// Small dot + label legend used by the chart panels (C-5.9).
  Widget _chartLegend(List<(Color, String)> items) {
    return Wrap(
      spacing: 14,
      runSpacing: 4,
      children: [
        for (var i = 0; i < items.length; i++)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: items[i].$1,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                items[i].$2,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
      ],
    );
  }

  /// How a sale was paid, for the transaction list: the methods of
  /// its COMPLETED payments when it has any (the money that actually
  /// settled), otherwise whatever payment rows exist; '-' when the
  /// sale carries no payment rows. Display metadata only — no
  /// figure is derived from it. The method ONLY: a bank transfer
  /// reference, when one exists, is rendered as its own second line
  /// under the method by [_paymentReferenceLabel] (C-8).
  String _paymentLabel(SaleWithDetails sale, AppLocalizations loc) {
    final completed = sale.payments
        .where((p) => p.status == PaymentStatus.completed)
        .toList();
    final source = completed.isNotEmpty ? completed : sale.payments;
    final labels = <String>{};
    for (final p in source) {
      labels.add(loc.t(p.paymentMethod.localizationKey));
    }
    return labels.isEmpty ? '-' : labels.join(', ');
  }

  /// The bank transfer reference line for the transaction list
  /// (C-8): over the SAME payment source set [_paymentLabel] uses
  /// (completed payments when any, else all payment rows), the first
  /// BANK TRANSFER payment carrying a non-blank reference contributes
  /// its persisted `payments.transaction_reference`, rendered as
  /// 'REF: ' followed by the reference. Null when no such payment exists —
  /// references are never shown for other methods and never
  /// fabricated for transfers that recorded none.
  String? _paymentReferenceLabel(SaleWithDetails sale, AppLocalizations loc) {
    final completed = sale.payments
        .where((p) => p.status == PaymentStatus.completed)
        .toList();
    final source = completed.isNotEmpty ? completed : sale.payments;
    for (final p in source) {
      if (p.paymentMethod != PaymentMethod.bankTransfer) continue;
      final reference = p.transactionReference?.trim();
      if (reference != null && reference.isNotEmpty) {
        return '${loc.t('transferRefPrefix')}: $reference';
      }
    }
    return null;
  }

  /// Invoice details dialog (C-8): opened by tapping a transaction
  /// row. Everything shown comes from the persisted
  /// [SaleWithDetails] — header (invoice number, sale date), one
  /// line per item (name, quantity, line total), the sale total,
  /// and one payment-method line per payment row. A transfer
  /// reference line is added ONLY under a bank transfer payment
  /// that actually recorded one; cash and other methods never show
  /// reference information.
  void _showInvoiceDetails(SaleWithDetails details, AppLocalizations loc) {
    final sale = details.sale;
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(loc.t('invoiceDetails')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${loc.t('invoiceNo')}: ${sale.invoiceNumber}'),
                const SizedBox(height: 4),
                Text(
                  '${loc.t('date')}: '
                  '${AppFormatters.dateTime(msToDateTime(sale.saleDate))}',
                ),
                const Divider(height: 24),
                for (final entry in details.items)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Expanded(child: Text(entry.medicine.name)),
                        Text(
                          AppFormatters.quantity(
                            ScaledValueConverter.storageToQuantity(
                              entry.item.quantity,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          AppFormatters.currency(
                            ScaledValueConverter.storageToMoney(
                              entry.item.total,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                const Divider(height: 24),
                Text(
                  '${loc.t('total')}: '
                  '${AppFormatters.currency(ScaledValueConverter.storageToMoney(sale.total))}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const Divider(height: 24),
                for (final payment in details.payments) ...[
                  Text(
                    '${loc.t('paymentMethod')}: '
                    '${loc.t(payment.paymentMethod.localizationKey)}',
                  ),
                  if (payment.paymentMethod == PaymentMethod.bankTransfer &&
                      (payment.transactionReference?.trim().isNotEmpty ??
                          false))
                    Text(
                      '${loc.t('transferReferenceLabel')}: '
                      '${payment.transactionReference!.trim()}',
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(loc.t('close')),
            ),
          ],
        );
      },
    );
  }
}

/// Doughnut colours per payment method — the C-5.1 dashboard
/// palette, reused so a method is the same colour on both pages.
Color _paymentMethodColor(PaymentMethod method) {
  switch (method) {
    case PaymentMethod.cash:
      return const Color(0xFF7C4DFF);
    case PaymentMethod.card:
      return const Color(0xFFF48FB1);
    case PaymentMethod.bankTransfer:
      return const Color(0xFF64B5F6);
    case PaymentMethod.mobilePayment:
      return const Color(0xFF2ECC71);
    case PaymentMethod.other:
      return const Color(0xFFFFB74D);
  }
}

// ---------------------------------------------------------------------
// Sales & Profit Trend bucketing (C-5.9). Pure functions of the
// selected range plus the DAO's own summary query: no new data-layer
// queries are introduced, so every bucket's revenue/profit carries
// the exact financial definitions of the KPI cards.
// ---------------------------------------------------------------------

/// One trend bucket with its aggregated values.
class ReportTrendPoint {
  final String label;

  /// Inclusive epoch-ms bounds of the bucket (pharmacy calendar).
  final int startMs;
  final int endMs;

  /// Σ net sales of the bucket (ReportDao definition).
  final double revenue;

  /// Σ gross profit of the bucket (ReportDao definition).
  final double profit;

  /// Σ purchase-order totals dated in the bucket — the stored
  /// `totalAmount` the Purchases module displays, converted once.
  /// This is purchase volume, NOT COGS.
  final double purchases;

  const ReportTrendPoint({
    required this.label,
    required this.startMs,
    required this.endMs,
    required this.revenue,
    required this.profit,
    required this.purchases,
  });
}

/// The bucket bounds + labels for a reports range, on the pharmacy
/// calendar: ranges of at most 10 days bucket daily, at most 70 days
/// bucket in 7-day weeks, longer ranges bucket by calendar month
/// (capped at the 24 most recent buckets). An unbounded (all-time)
/// range buckets as the last 12 calendar months.
List<({String label, int startMs, int endMs})> reportTrendBuckets({
  required DateTime? rangeStart,
  required DateTime? rangeEnd,
  DateTime? now,
}) {
  final location = PharmacyTime.location;
  tz.TZDateTime day(int y, int m, int d) => tz.TZDateTime(location, y, m, d);
  ({String label, int startMs, int endMs}) make(
    tz.TZDateTime first,
    tz.TZDateTime last,
    String label,
  ) => (
    label: label,
    startMs: PharmacyTime.dayRangeMs(first).startMs,
    endMs: PharmacyTime.dayRangeMs(last).endMs - 1,
  );

  if (rangeStart == null || rangeEnd == null) {
    final nowLocal = PharmacyTime.toLocal(now ?? DateTime.now());
    return [
      for (var i = 11; i >= 0; i--)
        make(
          day(nowLocal.year, nowLocal.month - i, 1),
          day(nowLocal.year, nowLocal.month - i + 1, 0),
          DateFormat(
            'MMM yyyy',
            'en_US',
          ).format(day(nowLocal.year, nowLocal.month - i, 1)),
        ),
    ];
  }

  final s = PharmacyTime.toLocal(rangeStart);
  final e = PharmacyTime.toLocal(rangeEnd);
  final totalDays =
      DateTime.utc(
        e.year,
        e.month,
        e.day,
      ).difference(DateTime.utc(s.year, s.month, s.day)).inDays +
      1;
  tz.TZDateTime startPlus(int offset) => day(s.year, s.month, s.day + offset);
  String dayLabel(tz.TZDateTime d) => DateFormat('d MMM', 'en_US').format(d);

  if (totalDays <= 10) {
    return [
      for (var i = 0; i < totalDays; i++)
        make(startPlus(i), startPlus(i), dayLabel(startPlus(i))),
    ];
  }
  if (totalDays <= 70) {
    final count = (totalDays + 6) ~/ 7;
    return [
      for (var i = 0; i < count; i++)
        make(
          startPlus(i * 7),
          startPlus(math.min(i * 7 + 6, totalDays - 1)),
          '${dayLabel(startPlus(i * 7))} – '
          '${dayLabel(startPlus(math.min(i * 7 + 6, totalDays - 1)))}',
        ),
    ];
  }
  final monthCount = (e.year - s.year) * 12 + (e.month - s.month) + 1;
  final skip = monthCount > 24 ? monthCount - 24 : 0;
  return [
    for (var i = skip; i < monthCount; i++)
      make(
        i == 0 ? day(s.year, s.month, s.day) : day(s.year, s.month + i, 1),
        i == monthCount - 1
            ? day(e.year, e.month, e.day)
            : day(s.year, s.month + i + 1, 0),
        DateFormat('MMM yyyy', 'en_US').format(day(s.year, s.month + i, 1)),
      ),
  ];
}

/// Loads the trend: one [IReportDao.getFinancialSummary] per bucket
/// (the exact KPI definitions, bucketed) plus one purchase-order
/// load whose totals are bucketed by order date.
Future<List<ReportTrendPoint>> loadReportTrend({
  required IReportDao reportDao,
  required IPurchaseDao purchaseDao,
  required String pharmacyId,
  required DateTime? rangeStart,
  required DateTime? rangeEnd,
  DateTime? now,
}) async {
  final bounds = reportTrendBuckets(
    rangeStart: rangeStart,
    rangeEnd: rangeEnd,
    now: now,
  );
  final summaries = await Future.wait(
    bounds.map(
      (b) => reportDao.getFinancialSummary(
        pharmacyId,
        startDate: DateTime.fromMillisecondsSinceEpoch(b.startMs),
        endDate: DateTime.fromMillisecondsSinceEpoch(b.endMs),
      ),
    ),
  );
  final purchases = await purchaseDao.getAll(pharmacyId);
  return [
    for (var i = 0; i < bounds.length; i++)
      ReportTrendPoint(
        label: bounds[i].label,
        startMs: bounds[i].startMs,
        endMs: bounds[i].endMs,
        revenue: summaries[i].netSales,
        profit: summaries[i].grossProfit,
        purchases: purchases
            .where(
              (p) =>
                  p.purchase.purchaseDate >= bounds[i].startMs &&
                  p.purchase.purchaseDate <= bounds[i].endMs,
            )
            .fold<double>(
              0,
              (sum, p) =>
                  sum +
                  ScaledValueConverter.storageToMoney(p.purchase.totalAmount),
            ),
      ),
  ];
}

// ---------------------------------------------------------------------
// Report tables (Phase E7, carried into C-5.9): one shared flex
// layout so headers and rows always align.
// ---------------------------------------------------------------------

Widget _headerCell(String text, int flex, {bool end = false}) {
  return Expanded(
    flex: flex,
    child: Padding(
      padding: const EdgeInsetsDirectional.only(end: 12),
      child: Text(
        text,
        textAlign: end ? TextAlign.end : TextAlign.start,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.bold,
          color: AppColors.textMuted,
        ),
      ),
    ),
  );
}

Widget _bodyCell(String text, int flex, {bool end = false, bool bold = false}) {
  return Expanded(
    flex: flex,
    child: Padding(
      padding: const EdgeInsetsDirectional.only(end: 12),
      child: Text(
        text,
        textAlign: end ? TextAlign.end : TextAlign.start,
        style: TextStyle(
          fontSize: 13,
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    ),
  );
}

class _TransactionHeader extends StatelessWidget {
  final AppLocalizations loc;
  const _TransactionHeader({required this.loc});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          _headerCell(loc.t('invoiceNo'), 3),
          _headerCell(loc.t('date'), 3),
          _headerCell(loc.t('cashier'), 2),
          _headerCell(loc.t('paymentMethod'), 2),
          _headerCell(loc.t('status'), 2),
          _headerCell(loc.t('total'), 2, end: true),
        ],
      ),
    );
  }
}

class _TransactionRow extends StatelessWidget {
  final String invoice;
  final String date;
  final String cashier;
  final String payment;

  /// Second line under the payment method (C-8): the bank transfer
  /// reference ('REF: …'), or null when the sale recorded none.
  final String? paymentReference;
  final StatusPresentation status;
  final String total;

  /// Tapping the row opens the invoice details dialog (C-8).
  final VoidCallback? onTap;

  const _TransactionRow({
    required this.invoice,
    required this.date,
    required this.cashier,
    required this.payment,
    this.paymentReference,
    required this.status,
    required this.total,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            _bodyCell(invoice, 3, bold: true),
            _bodyCell(date, 3),
            _bodyCell(cashier, 2),
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(payment, style: const TextStyle(fontSize: 13)),
                  if (paymentReference != null)
                    Text(
                      paymentReference!,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: status.toBadge(),
              ),
            ),
            _bodyCell(total, 2, end: true, bold: true),
          ],
        ),
      ),
    );
  }
}

/// Watchlist pill sub-tab (C-5.9), in the C-5.7 pill styling:
/// light-emerald with deep-emerald text when selected, a bordered
/// surface otherwise.
class _WatchlistPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _WatchlistPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.lightEmerald : AppColors.surface,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? AppColors.primary : AppColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? AppColors.deepEmerald : AppColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _LowStockHeader extends StatelessWidget {
  final AppLocalizations loc;
  const _LowStockHeader({required this.loc});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          _headerCell(loc.t('medicineName'), 3),
          _headerCell(loc.t('quantity'), 2, end: true),
          _headerCell(loc.t('reorderLevel'), 2, end: true),
          _headerCell(loc.t('status'), 2),
        ],
      ),
    );
  }
}

class _LowStockRow extends StatelessWidget {
  final StockReportRow row;
  final AppLocalizations loc;
  const _LowStockRow({required this.row, required this.loc});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          _bodyCell(row.medicineName, 3, bold: true),
          _bodyCell(AppFormatters.quantity(row.usableQuantity), 2, end: true),
          _bodyCell(AppFormatters.quantity(row.reorderLevel), 2, end: true),
          Expanded(
            flex: 2,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: StatusBadge.warning(loc.t('tabLowStock')),
            ),
          ),
        ],
      ),
    );
  }
}

class _NearExpiryHeader extends StatelessWidget {
  final AppLocalizations loc;
  const _NearExpiryHeader({required this.loc});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          _headerCell(loc.t('medicineName'), 3),
          _headerCell(loc.t('batchNumber'), 2),
          _headerCell(loc.t('expiry'), 2),
          _headerCell(loc.t('quantity'), 2, end: true),
          _headerCell(loc.t('reorderLevel'), 2, end: true),
          _headerCell(loc.t('status'), 2),
        ],
      ),
    );
  }
}

class _NearExpiryRow extends StatelessWidget {
  final ExpiryReportRow row;
  final double? reorderLevel;
  final AppLocalizations loc;
  const _NearExpiryRow({
    required this.row,
    required this.reorderLevel,
    required this.loc,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          _bodyCell(row.medicineName, 3, bold: true),
          _bodyCell(row.batchNumber, 2),
          _bodyCell(
            AppFormatters.dateCalendar(expiryStringToDate(row.expiryDate)),
            2,
          ),
          _bodyCell(AppFormatters.quantity(row.quantity), 2, end: true),
          _bodyCell(
            reorderLevel == null ? '-' : AppFormatters.quantity(reorderLevel!),
            2,
            end: true,
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: batchExpiryPresentation(row.expiryDate, loc).toBadge(),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------
// Phone-width card rows (360dp audit): the flex tables' headers ran
// together with no spacing and their status badges were squeezed,
// so below the table widths each row renders as a card — name +
// status badge on the first line, separated label/value pairs
// below. Same data, same localization keys; the tables above are
// unchanged at wider widths.
// ---------------------------------------------------------------------

Widget _labelValuePair(String label, String value) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(
          label,
          style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
        ),
      ),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          value,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
        ),
      ),
    ],
  );
}

class _LowStockCardRow extends StatelessWidget {
  final StockReportRow row;
  final AppLocalizations loc;
  const _LowStockCardRow({required this.row, required this.loc});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  row.medicineName,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(child: StatusBadge.warning(loc.t('tabLowStock'))),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 20,
            runSpacing: 4,
            children: [
              _labelValuePair(
                loc.t('quantity'),
                AppFormatters.quantity(row.usableQuantity),
              ),
              _labelValuePair(
                loc.t('reorderLevel'),
                AppFormatters.quantity(row.reorderLevel),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _NearExpiryCardRow extends StatelessWidget {
  final ExpiryReportRow row;
  final double? reorderLevel;
  final AppLocalizations loc;
  const _NearExpiryCardRow({
    required this.row,
    required this.reorderLevel,
    required this.loc,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  row.medicineName,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: batchExpiryPresentation(row.expiryDate, loc).toBadge(),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 20,
            runSpacing: 4,
            children: [
              _labelValuePair(loc.t('batchNumber'), row.batchNumber),
              _labelValuePair(
                loc.t('expiry'),
                AppFormatters.dateCalendar(expiryStringToDate(row.expiryDate)),
              ),
              _labelValuePair(
                loc.t('quantity'),
                AppFormatters.quantity(row.quantity),
              ),
              _labelValuePair(
                loc.t('reorderLevel'),
                reorderLevel == null
                    ? '-'
                    : AppFormatters.quantity(reorderLevel!),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TransactionCardRow extends StatelessWidget {
  final AppLocalizations loc;
  final String invoice;
  final String date;
  final String cashier;
  final String payment;
  final String? paymentReference;
  final StatusPresentation status;
  final String total;
  final VoidCallback? onTap;

  const _TransactionCardRow({
    required this.loc,
    required this.invoice,
    required this.date,
    required this.cashier,
    required this.payment,
    this.paymentReference,
    required this.status,
    required this.total,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    invoice,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      total,
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '$date • $cashier',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(payment, style: const TextStyle(fontSize: 13)),
                      if (paymentReference != null)
                        Text(
                          paymentReference!,
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.textMuted,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(child: status.toBadge()),
              ],
            ),
            // Labeled action (visibility rule): opening the invoice
            // must not be a hidden card tap.
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                icon: const Icon(Icons.receipt_long_outlined, size: 16),
                label: Text(loc.t('invoiceDetails')),
                style: TextButton.styleFrom(foregroundColor: AppColors.primary),
                onPressed: onTap,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
