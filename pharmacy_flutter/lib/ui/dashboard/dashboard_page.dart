import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/pharmacy_time.dart';
import '../../core/utils/scaled_values.dart';
import '../../core/utils/storage_values.dart';
import '../../data/daos/inventory_dao.dart';
import '../../data/daos/report_dao.dart';
import '../../data/daos/sale_dao.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../shared/load_error_state.dart';
import '../shared/responsive.dart';
import 'widgets/dashboard_panel.dart';
import 'widgets/doughnut_chart.dart';
import 'widgets/grouped_bar_chart.dart';
import 'widgets/kpi_card.dart';

/// Period modes of the Sales Overview chart (C-5.1).
enum SalesOverviewMode { last7Days, last30Days, thisMonth }

/// Presentation-only aggregation for the Sales Overview chart
/// (C-5.1): completed-sale totals bucketed on the pharmacy calendar,
/// computed from the Recent Sales stream data the page has already
/// loaded — no new queries. The completed-only basis matches the
/// net-sales figure on the KPI cards.
///
/// * [SalesOverviewMode.last7Days]: Monday–Sunday of the current
///   pharmacy week, each day paired with the same weekday of the
///   previous week.
/// * [SalesOverviewMode.last30Days]: each of the last 30 pharmacy
///   days paired with the day 30 days earlier.
/// * [SalesOverviewMode.thisMonth]: each day of the current month up
///   to today, paired with the same day-of-month in the previous
///   month (clamped to the previous month's last day).
({List<double> current, List<double> previous, List<String> labels})
salesOverviewBuckets(
  List<SaleWithDetails> sales,
  SalesOverviewMode mode, {
  DateTime? now,
}) {
  final location = PharmacyTime.location;
  final nowLocal = PharmacyTime.toLocal(now ?? DateTime.now());
  tz.TZDateTime day(int year, int month, int dayOfMonth) =>
      tz.TZDateTime(location, year, month, dayOfMonth);

  final List<tz.TZDateTime> currentDays;
  final List<tz.TZDateTime> previousDays;
  final List<String> labels;
  switch (mode) {
    case SalesOverviewMode.last7Days:
      final monday = day(
        nowLocal.year,
        nowLocal.month,
        nowLocal.day - (nowLocal.weekday - 1),
      );
      currentDays = List.generate(
        7,
        (i) => day(monday.year, monday.month, monday.day + i),
      );
      previousDays = List.generate(
        7,
        (i) => day(monday.year, monday.month, monday.day - 7 + i),
      );
      labels = currentDays
          .map((d) => DateFormat('EEE', 'en_US').format(d))
          .toList();
    case SalesOverviewMode.last30Days:
      currentDays = List.generate(
        30,
        (i) => day(nowLocal.year, nowLocal.month, nowLocal.day - 29 + i),
      );
      previousDays = currentDays
          .map((d) => day(d.year, d.month, d.day - 30))
          .toList();
      labels = List.generate(
        30,
        (i) => i % 5 == 0 ? '${currentDays[i].day}' : '',
      );
    case SalesOverviewMode.thisMonth:
      currentDays = List.generate(
        nowLocal.day,
        (i) => day(nowLocal.year, nowLocal.month, i + 1),
      );
      final previousMonthDays = day(nowLocal.year, nowLocal.month, 0).day;
      previousDays = currentDays
          .map(
            (d) => day(
              d.year,
              d.month - 1,
              d.day > previousMonthDays ? previousMonthDays : d.day,
            ),
          )
          .toList();
      labels = currentDays
          .map((d) => (d.day == 1 || d.day % 5 == 0) ? '${d.day}' : '')
          .toList();
  }

  String key(tz.TZDateTime d) => '${d.year}-${d.month}-${d.day}';
  final currentIndex = <String, int>{
    for (var i = 0; i < currentDays.length; i++) key(currentDays[i]): i,
  };
  final previousIndex = <String, int>{
    for (var i = 0; i < previousDays.length; i++) key(previousDays[i]): i,
  };
  final current = List<double>.filled(currentDays.length, 0);
  final previous = List<double>.filled(previousDays.length, 0);
  for (final s in sales) {
    if (s.sale.status != SaleStatus.completed) continue;
    final local = PharmacyTime.toLocal(msToDateTime(s.sale.saleDate));
    final k = '${local.year}-${local.month}-${local.day}';
    final amount = ScaledValueConverter.storageToMoney(s.sale.total);
    final ci = currentIndex[k];
    if (ci != null) {
      current[ci] += amount;
      continue;
    }
    final pi = previousIndex[k];
    if (pi != null) previous[pi] += amount;
  }
  return (current: current, previous: previous, labels: labels);
}

/// Doughnut colours per payment method (C-5.1 reference palette).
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

Future<void> _showInvoice(
  BuildContext context,
  SaleWithDetails sale,
  AppLocalizations loc,
) async {
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('${loc.t('invoiceNo')} ${sale.sale.invoiceNumber}'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(AppFormatters.dateTime(msToDateTime(sale.sale.saleDate))),
            const Divider(),
            ...sale.items.map(
              (item) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(child: Text(item.medicine.name)),
                    Text(
                      AppFormatters.currency(
                        ScaledValueConverter.storageToMoney(item.item.total),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(),
            Text(
              '${loc.t('total')}: ${AppFormatters.currency(ScaledValueConverter.storageToMoney(sale.sale.total))}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            // C-8 (Feature 3C): how the invoice was paid — one method
            // line per payment record, plus the transfer reference
            // line ONLY for a bank transfer that carries one (the
            // same rule as the Reports invoice dialog and receipt).
            if (sale.payments.isNotEmpty) ...[
              const Divider(),
              for (final payment in sale.payments) ...[
                Text(
                  '${loc.t('paymentMethod')}: '
                  '${loc.t(payment.paymentMethod.localizationKey)}',
                ),
                if (payment.paymentMethod == PaymentMethod.bankTransfer &&
                    payment.transactionReference != null &&
                    payment.transactionReference!.trim().isNotEmpty)
                  Text(
                    '${loc.t('transferReferenceLabel')}: '
                    '${payment.transactionReference!.trim()}',
                  ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(loc.t('close')),
        ),
      ],
    ),
  );
}

class DashboardPage extends ConsumerStatefulWidget {
  const DashboardPage({super.key});

  @override
  ConsumerState<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends ConsumerState<DashboardPage> {
  /// The dashboard queries as ONE stored future (Phase E4, findings
  /// A-1 / A-3 / F-6): created once per pharmacy and reused across
  /// rebuilds instead of being rebuilt — and refired — inside
  /// `build()`. [_reloadStats] drops it so Retry runs a new query.
  /// Entries: [0] today's financial summary, [1] yesterday's,
  /// [2] low-stock medicines, [3] this month's payment-method
  /// summaries, [4] this month's top-selling medicines (C-5.1).
  Future<List<dynamic>>? _statsFuture;
  String? _statsPharmacyId;

  /// The Recent Sales stream, held in state for the same reason: a
  /// rebuild must not resubscribe, and Retry recreates it.
  Stream<List<SaleWithDetails>>? _recentSalesStream;
  String? _recentSalesPharmacyId;

  /// Sales Overview period selection and selected chart bucket —
  /// local presentation state only (C-5.1).
  SalesOverviewMode _chartMode = SalesOverviewMode.last7Days;
  int? _selectedBucket;

  Future<List<dynamic>> _statsFutureFor(String pharmacyId) {
    if (_statsFuture == null || _statsPharmacyId != pharmacyId) {
      _statsPharmacyId = pharmacyId;
      // "Today" is the pharmacy's business day (Completion Phase B):
      // the calendar day in the pharmacy's configured timezone, not
      // the device clock's day. The DAO end bound is inclusive,
      // hence the -1 ms on the half-open range end.
      final todayRange = PharmacyTime.todayRangeMs();
      final startOfToday = DateTime.fromMillisecondsSinceEpoch(
        todayRange.startMs,
      );
      final endOfToday = DateTime.fromMillisecondsSinceEpoch(
        todayRange.endMs - 1,
      );
      // Yesterday on the same pharmacy calendar, for the KPI
      // comparison lines (C-5.1): local midnights built from
      // TZDateTime components, so DST days stay exact.
      final nowLocal = PharmacyTime.toLocal(DateTime.now());
      final yesterdayStart = tz.TZDateTime(
        PharmacyTime.location,
        nowLocal.year,
        nowLocal.month,
        nowLocal.day - 1,
      );
      final yesterdayEnd = tz.TZDateTime(
        PharmacyTime.location,
        nowLocal.year,
        nowLocal.month,
        nowLocal.day,
      );
      // This month: pharmacy-local month start to end of today,
      // following the reports page's inclusive-end convention.
      final monthStart = tz.TZDateTime(
        PharmacyTime.location,
        nowLocal.year,
        nowLocal.month,
        1,
      );
      final reportDao = ref.read(reportDaoProvider);
      _statsFuture = Future.wait([
        reportDao.getFinancialSummary(
          pharmacyId,
          startDate: startOfToday,
          endDate: endOfToday,
        ),
        reportDao.getFinancialSummary(
          pharmacyId,
          startDate: DateTime.fromMillisecondsSinceEpoch(
            yesterdayStart.millisecondsSinceEpoch,
          ),
          endDate: DateTime.fromMillisecondsSinceEpoch(
            yesterdayEnd.millisecondsSinceEpoch - 1,
          ),
        ),
        ref.read(inventoryServiceProvider).getLowStockMedicines(pharmacyId),
        reportDao.getPaymentMethodSummaries(
          pharmacyId,
          startDate: DateTime.fromMillisecondsSinceEpoch(
            monthStart.millisecondsSinceEpoch,
          ),
          endDate: endOfToday,
        ),
        reportDao.getTopSellingMedicines(
          pharmacyId,
          limit: 5,
          startDate: DateTime.fromMillisecondsSinceEpoch(
            monthStart.millisecondsSinceEpoch,
          ),
          endDate: endOfToday,
        ),
      ]);
    }
    return _statsFuture!;
  }

  Stream<List<SaleWithDetails>> _recentSalesStreamFor(String pharmacyId) {
    if (_recentSalesStream == null || _recentSalesPharmacyId != pharmacyId) {
      _recentSalesPharmacyId = pharmacyId;
      _recentSalesStream = ref.read(saleDaoProvider).watchAll(pharmacyId);
    }
    return _recentSalesStream!;
  }

  void _reloadStats() {
    setState(() {
      _statsFuture = null;
    });
  }

  void _reloadRecentSales() {
    setState(() {
      _recentSalesStream = null;
    });
  }

  /// KPI comparison line (C-5.1): percentage change of [today]
  /// against [yesterday] — or, with [points], the plain difference
  /// (used for the profit margin, a percentage-point difference).
  /// Returns null when yesterday's base is 0 and today's value is
  /// not: no honest percentage exists, so the line is omitted (the
  /// card keeps its fixed-height slot). A quiet day on both days
  /// shows "0.0%".
  ({String text, bool positive})? _comparison(
    double today,
    double yesterday,
    AppLocalizations loc, {
    bool points = false,
  }) {
    if (yesterday == 0) {
      if (today != 0) return null;
      return (text: '0.0% ${loc.t('fromYesterday')}', positive: true);
    }
    final value = points
        ? today - yesterday
        : (today - yesterday) / yesterday * 100;
    final sign = value > 0 ? '+' : '';
    return (
      text: '$sign${value.toStringAsFixed(1)}% ${loc.t('fromYesterday')}',
      positive: value >= 0,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final authState = ref.watch(authStateProvider);
    final pharmacyId = authState.currentPharmacy?.id ?? '';
    final loc = AppLocalizations.of(context);

    return Scaffold(
      body: SingleChildScrollView(
        // Phone widths reclaim 16dp of horizontal room; wider
        // layouts keep the established 24dp page padding.
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header: welcome + overview subtitle; notification bell
            // and date pill at the end (C-5.1). On phone widths the
            // bell + date pill would squeeze the welcome text into
            // a narrow column, so they drop to their own row under
            // it; wider layouts keep the single row.
            LayoutBuilder(
              builder: (context, constraints) {
                final welcomeBlock = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${loc.t('welcome')}, ${authState.currentUser?.name ?? "Admin"}',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      loc.t('todaySummary'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                );
                final actions = Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    // There is no notification backend in the app: the
                    // bell is presentation only and honestly reports
                    // that there is no data (C-5.1 limitation). It is
                    // a labeled pill, not an unlabeled icon the user
                    // has to guess (visibility rule).
                    OutlinedButton.icon(
                      icon: const Icon(Icons.notifications_outlined, size: 18),
                      label: Text(loc.t('notifications')),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.textPrimary,
                        backgroundColor: AppColors.surface,
                        side: const BorderSide(color: AppColors.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                      ),
                      onPressed: () {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(loc.t('noData'))),
                        );
                      },
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.calendar_month_outlined,
                            size: 18,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            AppFormatters.date(DateTime.now()),
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
                if (constraints.maxWidth < 600) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      welcomeBlock,
                      const SizedBox(height: 12),
                      actions,
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: welcomeBlock),
                    const SizedBox(width: 12),
                    actions,
                  ],
                );
              },
            ),
            const SizedBox(height: 24),

            FutureBuilder(
              future: _statsFutureFor(pharmacyId),
              builder: (context, AsyncSnapshot<List<dynamic>> snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                // Phase E4 (finding A-1): a failed stats query is an
                // explicit error state — never 0-valued cards
                // indistinguishable from a genuinely quiet day.
                if (snapshot.hasError) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: LoadErrorState(onRetry: _reloadStats),
                  );
                }

                final todaySummary = snapshot.data![0] as SalesFinancialSummary;
                final yesterdaySummary =
                    snapshot.data![1] as SalesFinancialSummary;
                final lowStock = snapshot.data![2] as List<LowStockMedicine>;
                final paymentSummaries =
                    snapshot.data![3] as List<PaymentMethodSummary>;
                final topSelling =
                    snapshot.data![4] as List<TopSellingMedicine>;

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _kpiRow(todaySummary, yesterdaySummary, loc),
                    const SizedBox(height: 20),
                    _analyticsRow(pharmacyId, loc),
                    const SizedBox(height: 20),
                    _bottomRow(paymentSummaries, topSelling, lowStock, loc),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  // -----------------------------------------------------------------
  // KPI row (C-5.1): exactly four pastel cards.
  // -----------------------------------------------------------------

  Widget _kpiRow(
    SalesFinancialSummary today,
    SalesFinancialSummary yesterday,
    AppLocalizations loc,
  ) {
    final todayAvg = today.totalTransactions > 0
        ? today.netSales / today.totalTransactions
        : 0.0;
    final yesterdayAvg = yesterday.totalTransactions > 0
        ? yesterday.netSales / yesterday.totalTransactions
        : 0.0;
    final salesCmp = _comparison(today.netSales, yesterday.netSales, loc);
    final txnCmp = _comparison(
      today.totalTransactions.toDouble(),
      yesterday.totalTransactions.toDouble(),
      loc,
    );
    final avgCmp = _comparison(todayAvg, yesterdayAvg, loc);
    final marginCmp = _comparison(
      today.grossMarginPercentage,
      yesterday.grossMarginPercentage,
      loc,
      points: true,
    );

    final cards = [
      KpiCard(
        label: loc.t('todaySales'),
        value: AppFormatters.currency(today.netSales),
        icon: Icons.trending_up,
        background: AppColors.kpiGreen,
        comparisonText: salesCmp?.text,
        comparisonPositive: salesCmp?.positive ?? true,
        onTap: () => context.go('/reports'),
        tapHintLabel: loc.t('viewAll'),
      ),
      KpiCard(
        label: loc.t('totalTransactions'),
        value: '${today.totalTransactions}',
        icon: Icons.shopping_cart_outlined,
        background: AppColors.kpiYellow,
        comparisonText: txnCmp?.text,
        comparisonPositive: txnCmp?.positive ?? true,
        onTap: () => context.go('/reports'),
        tapHintLabel: loc.t('viewAll'),
      ),
      KpiCard(
        label: loc.t('averageTransaction'),
        value: AppFormatters.currency(todayAvg),
        icon: Icons.credit_card_outlined,
        background: AppColors.kpiBlue,
        comparisonText: avgCmp?.text,
        comparisonPositive: avgCmp?.positive ?? true,
        onTap: () => context.go('/reports'),
        tapHintLabel: loc.t('viewAll'),
      ),
      KpiCard(
        label: loc.t('profitMargin'),
        value: '${today.grossMarginPercentage.toStringAsFixed(1)} %',
        icon: Icons.percent,
        background: AppColors.kpiPurple,
        comparisonText: marginCmp?.text,
        comparisonPositive: marginCmp?.positive ?? true,
        onTap: () => context.go('/reports'),
        tapHintLabel: loc.t('viewAll'),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (AppBreakpoints.isCompactWidth(constraints.maxWidth)) {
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
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(width: 16),
                Expanded(child: cards[i]),
              ],
            ],
          ),
        );
      },
    );
  }

  // -----------------------------------------------------------------
  // Analytics row (C-5.1): Sales Overview + Recent Transactions.
  // Both panels consume the Recent Sales stream.
  // -----------------------------------------------------------------

  Widget _analyticsRow(String pharmacyId, AppLocalizations loc) {
    return StreamBuilder<List<SaleWithDetails>>(
      stream: _recentSalesStreamFor(pharmacyId),
      builder: (context, snapshot) {
        final overview = DashboardPanel(
          title: loc.t('salesOverview'),
          // The period selector is the widest fixed trailing in
          // the app. DashboardPanel drops it under the title on
          // narrow panels; there it stretches to the full panel
          // width with the three options sharing the space, so
          // every option is always visible — never behind
          // horizontal scroll (visibility rule). At desktop widths
          // it renders at its natural size, unchanged.
          trailing: MediaQuery.sizeOf(context).width < 600
              ? SizedBox(
                  width: double.infinity,
                  child: _periodSelector(loc, expand: true),
                )
              : _periodSelector(loc),
          child: _overviewBody(snapshot, loc),
        );
        final recent = DashboardPanel(
          title: loc.t('recentSales'),
          trailing: TextButton(
            onPressed: () => context.go('/reports'),
            child: Text(loc.t('viewAll')),
          ),
          child: _recentBody(snapshot, loc),
        );
        return LayoutBuilder(
          builder: (context, constraints) {
            if (AppBreakpoints.isCompactWidth(constraints.maxWidth)) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [overview, const SizedBox(height: 20), recent],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 5, child: overview),
                const SizedBox(width: 20),
                Expanded(flex: 3, child: recent),
              ],
            );
          },
        );
      },
    );
  }

  Widget _periodSelector(AppLocalizations loc, {bool expand = false}) {
    final options = <(SalesOverviewMode, String)>[
      (SalesOverviewMode.last7Days, loc.t('last7Days')),
      (SalesOverviewMode.last30Days, loc.t('last30Days')),
      (SalesOverviewMode.thisMonth, loc.t('thisMonth')),
    ];
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: options.map((option) {
          final selected = option.$1 == _chartMode;
          final chip = InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () {
              setState(() {
                _chartMode = option.$1;
                _selectedBucket = null;
              });
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: selected ? AppColors.lightEmerald : Colors.transparent,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Text(
                option.$2,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? AppColors.deepEmerald : AppColors.textMuted,
                ),
              ),
            ),
          );
          return expand ? Expanded(child: chip) : chip;
        }).toList(),
      ),
    );
  }

  Widget _overviewBody(
    AsyncSnapshot<List<SaleWithDetails>> snapshot,
    AppLocalizations loc,
  ) {
    // Phase E4 (finding A-1): a stream error is an error state with
    // Retry in BOTH panels that consume the stream (C-5.1).
    if (snapshot.hasError) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: LoadErrorState(onRetry: _reloadRecentSales),
      );
    }
    if (!snapshot.hasData) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: CircularProgressIndicator(),
        ),
      );
    }
    final sales = snapshot.data!;
    final buckets = salesOverviewBuckets(sales, _chartMode);
    final hasData =
        buckets.current.any((v) => v > 0) || buckets.previous.any((v) => v > 0);
    if (!hasData) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(child: Text(loc.t('noData'))),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GroupedBarChart(
          currentValues: buckets.current,
          previousValues: buckets.previous,
          labels: buckets.labels,
          currentLabel: loc.t('currentPeriod'),
          previousLabel: loc.t('previousPeriod'),
          formatValue: (v) => AppFormatters.currency(v),
          selectedIndex: _selectedBucket,
          onSelect: (index) {
            setState(() {
              _selectedBucket = index;
            });
          },
        ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 18,
          runSpacing: 6,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 12, height: 12, color: AppColors.chartGreen),
                const SizedBox(width: 6),
                Text(
                  loc.t('currentPeriod'),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 12,
                  height: 12,
                  color: AppColors.chartGreenLight,
                ),
                const SizedBox(width: 6),
                Text(
                  loc.t('previousPeriod'),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }

  Widget _recentBody(
    AsyncSnapshot<List<SaleWithDetails>> snapshot,
    AppLocalizations loc,
  ) {
    if (snapshot.hasError) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: LoadErrorState(onRetry: _reloadRecentSales),
      );
    }
    if (!snapshot.hasData) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: CircularProgressIndicator(),
        ),
      );
    }
    final sales = snapshot.data!;
    if (sales.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(child: Text(loc.t('noSalesYet'))),
      );
    }
    final displaySales = sales.take(5).toList();
    final timeFormat = DateFormat('HH:mm');
    String paymentLabel(SaleWithDetails sale) => sale.payments.isEmpty
        ? '—'
        : loc.t(sale.payments.first.paymentMethod.localizationKey);
    // Phone widths: stacked card rows with every field visible and
    // a labeled Invoice Details action — no hidden tap target, no
    // truncated invoice number or payment method.
    if (MediaQuery.sizeOf(context).width < 600) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < displaySales.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          displaySales[i].sale.invoiceNumber,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        timeFormat.format(
                          PharmacyTime.toLocal(
                            msToDateTime(displaySales[i].sale.saleDate),
                          ),
                        ),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${loc.t('paymentMethod')}: '
                    '${paymentLabel(displaySales[i])}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textMuted,
                    ),
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton.icon(
                      icon: const Icon(Icons.receipt_long_outlined, size: 16),
                      label: Text(loc.t('invoiceDetails')),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.primary,
                      ),
                      onPressed: () =>
                          _showInvoice(context, displaySales[i], loc),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      );
    }
    TextStyle headerStyle = const TextStyle(
      fontWeight: FontWeight.bold,
      fontSize: 12,
      color: AppColors.textMuted,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              flex: 3,
              child: Text(loc.t('invoiceNo'), style: headerStyle),
            ),
            const SizedBox(width: 8),
            Expanded(flex: 2, child: Text(loc.t('time'), style: headerStyle)),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: Text(loc.t('paymentMethod'), style: headerStyle),
            ),
          ],
        ),
        const Divider(height: 16),
        for (var i = 0; i < displaySales.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: InkWell(
                    onTap: () => _showInvoice(context, displaySales[i], loc),
                    child: Text(
                      displaySales[i].sale.invoiceNumber,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: Text(
                    timeFormat.format(
                      PharmacyTime.toLocal(
                        msToDateTime(displaySales[i].sale.saleDate),
                      ),
                    ),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: Text(
                    displaySales[i].payments.isEmpty
                        ? '—'
                        : loc.t(
                            displaySales[i]
                                .payments
                                .first
                                .paymentMethod
                                .localizationKey,
                          ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // -----------------------------------------------------------------
  // Bottom row (C-5.1): Payment Methods, Top Selling Products,
  // Low Stock Alerts.
  // -----------------------------------------------------------------

  Widget _bottomRow(
    List<PaymentMethodSummary> paymentSummaries,
    List<TopSellingMedicine> topSelling,
    List<LowStockMedicine> lowStock,
    AppLocalizations loc,
  ) {
    final panels = [
      DashboardPanel(
        title: loc.t('paymentMethods'),
        child: _paymentMethodsBody(paymentSummaries, loc),
      ),
      DashboardPanel(
        title: loc.t('topSellingProducts'),
        child: _topSellingBody(topSelling, loc),
      ),
      DashboardPanel(
        title: loc.t('lowStockAlerts'),
        titleLeading: const Icon(
          Icons.warning_amber_rounded,
          color: AppColors.error,
          size: 20,
        ),
        child: _lowStockBody(lowStock, loc),
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        if (AppBreakpoints.isCompactWidth(constraints.maxWidth)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < panels.length; i++) ...[
                if (i > 0) const SizedBox(height: 20),
                panels[i],
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < panels.length; i++) ...[
              if (i > 0) const SizedBox(width: 20),
              Expanded(child: panels[i]),
            ],
          ],
        );
      },
    );
  }

  Widget _paymentMethodsBody(
    List<PaymentMethodSummary> summaries,
    AppLocalizations loc,
  ) {
    final total = summaries.fold<double>(0, (sum, s) => sum + s.totalAmount);
    final active = summaries.where((s) => s.totalAmount > 0).toList();
    if (total <= 0 || active.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(child: Text(loc.t('noData'))),
      );
    }
    final doughnut = SizedBox(
      width: 168,
      height: 168,
      child: Stack(
        alignment: Alignment.center,
        children: [
          DoughnutChart(
            segments: active
                .map(
                  (s) => DoughnutSegment(
                    value: s.totalAmount,
                    color: _paymentMethodColor(s.method),
                  ),
                )
                .toList(),
          ),
          SizedBox(
            width: 108,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    AppFormatters.currency(total),
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  loc.t('totalTransactionThisMonth'),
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: active.map((s) {
        final pct = s.totalAmount / total * 100;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: _paymentMethodColor(s.method),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  loc.t(s.method.localizationKey),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              Text(
                '${pct.toStringAsFixed(1)} %',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
    // Phone widths: the 168dp doughnut beside the legend leaves
    // the legend ~90dp (method names and percentages squeeze or
    // overflow), so stack the legend under a centred doughnut.
    // Wider panels keep the side-by-side layout.
    return LayoutBuilder(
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
    );
  }

  Widget _topSellingBody(
    List<TopSellingMedicine> topSelling,
    AppLocalizations loc,
  ) {
    if (topSelling.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(child: Text(loc.t('noData'))),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < topSelling.length; i++) ...[
          if (i > 0) const Divider(height: 14),
          Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: const BoxDecoration(
                  color: AppColors.lightEmerald,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  '${i + 1}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: AppColors.deepEmerald,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  topSelling[i].medicineName,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${AppFormatters.quantity(topSelling[i].totalQuantity)} ${loc.t('unitsSold')}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _lowStockBody(List<LowStockMedicine> lowStock, AppLocalizations loc) {
    if (lowStock.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(child: Text(loc.t('noData'))),
      );
    }
    final display = lowStock.take(5).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < display.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          Material(
            color: AppColors.lightEmerald,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => context.go('/inventory?tab=lowstock'),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            display[i].medicine.name,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          loc
                              .t('lowStockLeft')
                              .replaceAll(
                                '{count}',
                                AppFormatters.quantity(display[i].currentStock),
                              ),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: AppColors.error,
                          ),
                        ),
                      ],
                    ),
                    // Visible action label on phones: the row tap
                    // (to Inventory low-stock) must not be hidden.
                    if (MediaQuery.sizeOf(context).width < 600) ...[
                      const SizedBox(height: 6),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              loc.t('viewAll'),
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: AppColors.deepEmerald,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.arrow_forward,
                            size: 14,
                            color: AppColors.deepEmerald,
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
