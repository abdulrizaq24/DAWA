import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/errors/exceptions.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/scaled_values.dart';
import '../../data/daos/medicine_dao.dart';
import '../../data/daos/sale_dao.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/sale_service.dart';
import '../reports/export_saver.dart';
import '../shared/error_messages.dart';
import '../shared/pin_authorization_dialog.dart';
import '../shared/load_error_state.dart';
import '../shared/responsive.dart';

class SalesPage extends ConsumerStatefulWidget {
  const SalesPage({super.key});

  @override
  ConsumerState<SalesPage> createState() => _SalesPageState();
}

class _SalesPageState extends ConsumerState<SalesPage> {
  final _searchController = TextEditingController();
  final List<SaleCartItemInput> _cart = [];
  PaymentMethod _selectedPaymentMethod = PaymentMethod.cash;
  final _paidAmountController = TextEditingController();

  /// C-7 (Feature 3): the customer's optional bank-transfer reference,
  /// collected in the payment section (never in the PIN dialog — the
  /// PIN identifies the authorizing employee, this identifies the
  /// customer's payment). Lives in State so the value survives
  /// payment-method switches while the form stays open; it is only
  /// submitted when the selected method is Bank Transfer.
  final _transferReferenceController = TextEditingController();
  bool _isProcessing = false;

  /// C-10: while the mobile cart sheet is open, this holds the
  /// sheet's own rebuild callback. The sheet's content lives in the
  /// sheet route's subtree, so this page's setState alone cannot
  /// refresh it (quantity steppers, the payment dropdown, the live
  /// change bar would go stale); the setState override below nudges
  /// the sheet after every state change. Null whenever the sheet is
  /// closed — always, on desktop, where it never opens.
  VoidCallback? _cartSheetRefresh;

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _cartSheetRefresh?.call();
  }

  /// C-5.2: the dosage-form filter selection (null = All Products).
  /// Purely presentational: it narrows which of the already-loaded
  /// catalog medicines the grid displays. No query, stock check, or
  /// cart behaviour depends on it.
  String? _selectedDosageForm;

  // Phase E4 (finding F-6): the catalog stream and the sellable-stock
  // map are STORED in state. Previously every grid cell created its
  // own getTotalAvailableStock future — N queries per grid, refired
  // on every rebuild, rendering stock 0 (and an un-tappable cell)
  // while in flight. Now ONE query loads the whole pharmacy's stock
  // map; it is dropped after a successful checkout (stock changed)
  // and by the error state's Retry.
  Stream<List<MedicineWithCategory>>? _catalogStream;
  String? _catalogKey;
  Future<Map<String, int>>? _stockMapFuture;
  String? _stockMapPharmacyId;

  Stream<List<MedicineWithCategory>> _catalogStreamFor(String pharmacyId) {
    final key = '$pharmacyId|${_searchController.text}';
    if (_catalogStream == null || _catalogKey != key) {
      _catalogKey = key;
      _catalogStream = ref
          .read(medicineDaoProvider)
          .watchAll(pharmacyId, searchQuery: _searchController.text);
    }
    return _catalogStream!;
  }

  Future<Map<String, int>> _stockMapFutureFor(String pharmacyId) {
    if (_stockMapFuture == null || _stockMapPharmacyId != pharmacyId) {
      _stockMapPharmacyId = pharmacyId;
      _stockMapFuture = ref
          .read(batchDaoProvider)
          .getAvailableStockByMedicine(pharmacyId);
    }
    return _stockMapFuture!;
  }

  void _reloadCatalog() {
    setState(() {
      _catalogStream = null;
    });
  }

  void _reloadStockMap() {
    setState(() {
      _stockMapFuture = null;
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _paidAmountController.dispose();
    _transferReferenceController.dispose();
    super.dispose();
  }

  double get _subtotal =>
      _cart.fold(0.0, (s, i) => s + (i.quantity * i.unitPrice));
  double get _totalDiscount => _cart.fold(0.0, (s, i) => s + i.discount);
  double get _grandTotal => _subtotal - _totalDiscount;

  /// C-5.2 change-due math, extracted verbatim from build() (C-10)
  /// so the mobile cart sheet computes the identical value: an
  /// empty paid field means "paid in full", so the change due is
  /// 0; an unparseable entry counts as 0 paid. The checkout path
  /// still parses the controller itself.
  double get _changeDue {
    final paidText = _paidAmountController.text.trim();
    final paidForChange = paidText.isEmpty
        ? _grandTotal
        : (double.tryParse(paidText) ?? 0);
    return paidForChange > _grandTotal ? paidForChange - _grandTotal : 0.0;
  }

  void _addToCart(MedicineWithCategory med, double availableStock) {
    final loc = AppLocalizations.of(context);
    if (availableStock <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.t('medicineExpired')),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    final existingIndex = _cart.indexWhere(
      (i) => i.medicineId == med.medicine.id,
    );
    if (existingIndex >= 0) {
      final current = _cart[existingIndex];
      if (current.quantity + 1 > availableStock) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(loc.t('exceedsStock')),
            backgroundColor: AppColors.warning,
          ),
        );
        return;
      }
      setState(() {
        _cart[existingIndex] = SaleCartItemInput(
          medicineId: current.medicineId,
          medicineName: current.medicineName,
          quantity: current.quantity + 1,
          unitPrice: current.unitPrice,
          discount: current.discount,
        );
      });
    } else {
      setState(() {
        _cart.add(
          SaleCartItemInput(
            medicineId: med.medicine.id,
            medicineName: med.medicine.name,
            quantity: 1,
            unitPrice: ScaledValueConverter.storageToMoney(
              med.medicine.sellingPrice,
            ),
          ),
        );
      });
    }
  }

  void _updateQuantity(int index, double newQty) {
    if (newQty <= 0) {
      setState(() => _cart.removeAt(index));
    } else {
      final current = _cart[index];
      setState(() {
        _cart[index] = SaleCartItemInput(
          medicineId: current.medicineId,
          medicineName: current.medicineName,
          quantity: newQty,
          unitPrice: current.unitPrice,
          discount: current.discount,
        );
      });
    }
  }

  Future<void> _handleCheckout() async {
    final loc = AppLocalizations.of(context);
    if (_cart.isEmpty) return;

    final authState = ref.read(authStateProvider);
    final pharmacyId = authState.currentPharmacy?.id ?? '';
    final pharmacyName = authState.currentPharmacy?.name ?? 'DAWA';

    final paidAmount =
        double.tryParse(_paidAmountController.text) ?? _grandTotal;

    if (paidAmount < _grandTotal) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.t('paymentInsufficient')),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    // C-7 (Feature 3): the transfer reference only exists for Bank
    // Transfer payments; trim it, and treat blank as absent (null).
    // Optional by design — an empty reference never blocks the sale.
    final transferReferenceText =
        _selectedPaymentMethod == PaymentMethod.bankTransfer
        ? _transferReferenceController.text.trim()
        : '';

    setState(() => _isProcessing = true);
    try {
      final saleService = ref.read(saleServiceProvider);
      // Feature D: checkout is authorized by the sales PIN of the
      // staff member finalizing the sale. The shared dialog collects
      // the PIN and runs createSale with it; the service verifies
      // the PIN and attributes the sale to its owner (soldById is
      // derived there, never supplied by this page). A failed PIN
      // keeps the dialog open with a safe error; cancelling aborts
      // checkout with no sale and no stock movement.
      final saleResult = await showPinAuthorizationDialog<SaleWithDetails>(
        context,
        onAuthorize: (pin) => saleService.createSale(
          pharmacyId: pharmacyId,
          salesPin: pin,
          items: _cart,
          payment: SalePaymentInput(
            method: _selectedPaymentMethod,
            amount: paidAmount,
            transactionReference: transferReferenceText.isEmpty
                ? null
                : transferReferenceText,
          ),
        ),
      );
      if (saleResult == null) return;

      final change = paidAmount - _grandTotal;

      if (!mounted) return;

      setState(() {
        // The sale consumed stock: drop the cached stock map so the
        // grid reloads it (Phase E4, finding F-6).
        _stockMapFuture = null;
        _cart.clear();
        _paidAmountController.clear();
        _transferReferenceController.clear();
      });

      // Show Success Dialog with Change & Print Receipt option
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.check_circle, color: AppColors.success),
              SizedBox(width: 8),
              Text(loc.t('transactionSuccess')),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${loc.t('invoiceNo')} ${saleResult.sale.invoiceNumber}'),
              const SizedBox(height: 8),
              // Use the persisted sale total, not _grandTotal: the cart has
              // already been cleared at this point, so _grandTotal is 0.
              Text(
                '${loc.t('total')}: ${AppFormatters.currency(ScaledValueConverter.storageToMoney(saleResult.sale.total))}',
              ),
              Text(
                '${loc.t('paidAmount')}: ${AppFormatters.currency(paidAmount)}',
              ),
              const Divider(height: 20),
              Text(
                '${loc.t('change')} ${AppFormatters.currency(change)}',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
          actions: [
            OutlinedButton.icon(
              icon: const Icon(Icons.print),
              label: Text(loc.t('printReceipt')),
              onPressed: () async {
                final exportService = ref.read(exportServiceProvider);
                try {
                  final bytes = await exportService.generateReceiptPdf(
                    saleResult,
                    pharmacyName,
                    requestedById:
                        ref.read(authStateProvider).currentUser?.id ?? '',
                    loc: loc,
                  );
                  // Deliver the generated bytes (Phase E7, finding
                  // B-6): through the same save mechanism the Excel
                  // export uses — a real file in the documents
                  // directory on IO platforms, a browser download on
                  // web. Success is shown ONLY after delivery
                  // returns; generation alone is not success. (The
                  // pre-E7 code discarded the bytes and still showed
                  // success.)
                  final savedTo = await saveExportFile(
                    'receipt-${saleResult.sale.invoiceNumber}.pdf',
                    bytes,
                    mimeType: 'application/pdf',
                  );
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('${loc.t('receiptSaved')} $savedTo'),
                      ),
                    );
                  }
                } catch (e) {
                  // Generation AND delivery failures land here: no
                  // success message, a localized error instead
                  // (Phase E6, finding E-7).
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(localizedErrorMessage(loc, e)),
                        backgroundColor: AppColors.error,
                      ),
                    );
                  }
                }
              },
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(loc.t('close')),
            ),
          ],
        ),
      );

      // C-10: when checkout was launched from the mobile cart
      // sheet, the sale is complete and the sheet's cart is now
      // empty — close the sheet so the cashier lands back on the
      // catalog, where the desktop flow also leaves them. (The
      // sheet route is the top route at this point: the success
      // dialog above it has already been dismissed.)
      if (_cartSheetRefresh != null && mounted) {
        Navigator.of(context).pop();
      }
    } on RestrictedMedicineException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${loc.t('restrictedMedicineBlocked')} '
              '(${e.medicineNames.join(', ')})',
            ),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(localizedErrorMessage(loc, e)),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// C-5.2: dosage-form → icon (presentation only). The mapping keys
  /// off substrings of the raw data string, so any dosage form the
  /// catalog carries gets a sensible glyph.
  IconData _dosageFormIcon(String form) {
    final f = form.toLowerCase();
    if (f.contains('syrup') || f.contains('suspension')) {
      return Icons.local_drink_outlined;
    }
    if (f.contains('injection') || f.contains('injectable')) {
      return Icons.vaccines;
    }
    if (f.contains('ointment') || f.contains('cream') || f.contains('gel')) {
      return Icons.spa_outlined;
    }
    if (f.contains('drop')) return Icons.water_drop_outlined;
    if (f.contains('tablet') || f.contains('capsule')) {
      return Icons.medication;
    }
    return Icons.medication_outlined;
  }

  /// C-5.2: the pastel tile palette (background, icon tone) cycled
  /// deterministically by position, so a given arrangement always
  /// renders the same colours.
  (Color, Color) _tilePalette(int index) {
    const palette = <(Color, Color)>[
      (AppColors.tileGreen, AppColors.tileGreenIcon),
      (AppColors.tileYellow, AppColors.tileYellowIcon),
      (AppColors.tileBlue, AppColors.tileBlueIcon),
      (AppColors.tilePurple, AppColors.tilePurpleIcon),
      (AppColors.tilePink, AppColors.tilePinkIcon),
    ];
    return palette[index % palette.length];
  }

  /// C-5.2 header: POS identity on the start side; pharmacy +
  /// offline pill, notification bell, and user chip on the end side.
  /// Presentation only — the offline pill is a static indicator of
  /// the app's offline-first architecture (no connectivity plugin is
  /// consulted), and the bell has no backend: like the C-5.1
  /// dashboard bell it honestly reports that there is no data.
  Widget _buildHeader(
    BuildContext context,
    AppLocalizations loc,
    AuthState authState, {
    required bool showOffline,
    bool compactHeader = false,
  }) {
    final pharmacyName = authState.currentPharmacy?.name ?? 'DAWA';
    final userName = authState.currentUser?.name ?? loc.t('user');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 2),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppColors.primary,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.point_of_sale,
              color: Colors.white,
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  loc.t('pos'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  loc.t('posSubtitle'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          // Pharmacy + offline pill. The pill's texts are width-
          // capped (a Flexible inside a min-sized Row does not
          // reliably shrink them — at 900 px in Arabic at 130% text
          // scale the uncapped pill overflowed its slot), and below
          // 1100 px the offline label is dropped so the pill shrinks
          // to the pharmacy name instead of squeezing the title.
          // C-10: on phones (compactHeader) the pill is dropped
          // entirely — even capped, its icon + name cannot shrink
          // below ~100 px, and at 360 px the header's Flexible slot
          // collapses to a few pixels and the pill's inner Row
          // overflows (verified: 97 px with real Roboto metrics).
          // The pharmacy identity stays visible in the shell's
          // AppBar/drawer on mobile.
          if (!compactHeader)
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.storefront,
                      size: 16,
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 130),
                      child: Text(
                        pharmacyName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (showOffline) ...[
                      const SizedBox(width: 10),
                      Container(
                        width: 8,
                        height: 8,
                        decoration: const BoxDecoration(
                          color: AppColors.success,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 130),
                        child: Text(
                          loc.t('offlineMode'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppColors.success,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          const SizedBox(width: 10),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: IconButton(
              icon: const Icon(Icons.notifications_outlined, size: 20),
              tooltip: loc.t('notifications'),
              color: AppColors.textPrimary,
              onPressed: () {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(loc.t('noData'))));
              },
            ),
          ),
          const SizedBox(width: 10),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: AppColors.lightEmerald,
                child: Text(
                  userName.isNotEmpty ? userName[0].toUpperCase() : 'U',
                  style: const TextStyle(
                    color: AppColors.deepEmerald,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
              // C-10: on phones the user NAME is dropped (the
              // avatar initial stays) — together with the dropped
              // pharmacy pill it gives the title room to breathe.
              if (!compactHeader) ...[
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 140),
                  child: Text(
                    userName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// C-5.2 filter strip: 'All Products' plus one chip per distinct
  /// dosage form in the LOADED catalog snapshot. Pure presentation —
  /// the selection only narrows which already-loaded medicines the
  /// grid displays; the catalog stream, search, and stock queries
  /// are untouched.
  Widget _buildFilterStrip(
    AppLocalizations loc,
    List<String> forms,
    String? selected,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      padding: const EdgeInsets.all(8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final chips = <Widget>[
            _filterChip(
              label: loc.t('allProducts'),
              icon: Icons.grid_view,
              isSelected: selected == null,
              onTap: () => setState(() => _selectedDosageForm = null),
            ),
            for (final form in forms)
              _filterChip(
                label: form,
                icon: _dosageFormIcon(form),
                isSelected: selected == form,
                onTap: () => setState(() => _selectedDosageForm = form),
              ),
          ];
          // Phone: every chip visible, wrapping to the next line
          // (user rule: nothing behind horizontal scroll).
          if (constraints.maxWidth < 600) {
            return Wrap(spacing: 8, runSpacing: 8, children: chips);
          }
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < chips.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  chips[i],
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _filterChip({
    required String label,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: isSelected ? AppColors.lightEmerald : Colors.transparent,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 16,
                color: isSelected ? AppColors.deepEmerald : AppColors.textMuted,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  color: isSelected
                      ? AppColors.deepEmerald
                      : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// C-5.2 cart quantity stepper: a small circular light-green
  /// button; its behaviour (tooltip + callback) is exactly the
  /// pre-C-5.2 IconButton's.
  Widget _stepperButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppColors.lightEmerald,
        shape: const CircleBorder(),
        child: InkWell(
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(icon, size: 15, color: AppColors.deepEmerald),
          ),
        ),
      ),
    );
  }

  /// The cart & checkout panel's contents: header, line items
  /// with quantity steppers, and the summary/payment section
  /// (payment method, bank-transfer reference, paid amount,
  /// change bar, checkout button). Extracted verbatim from the
  /// desktop Row (C-10) so the mobile cart sheet hosts the SAME
  /// panel — same widgets, same state, same checkout path; only
  /// the frame around it differs (fixed-width side pane on
  /// desktop, modal bottom sheet on phones).
  Widget _buildCartPanel(
    AppLocalizations loc,
    ThemeData theme,
    double changeDue,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final panelHeight = constraints.maxHeight;
        // Short panel (540/600 px viewports, or the phone sheet
        // with the keyboard up): the summary below tightens its
        // spacings so the whole checkout block — PAY NOW
        // included — stays visible without scrolling.
        final compactSummary = panelHeight < 560;
        // Cap for the summary section: everything except the
        // cart header (24 px padding + title row, or the 40 px
        // Clear button when the cart has items) and the two
        // dividers, plus a small safety margin for large text
        // scales. The summary takes its natural height up to
        // this cap and only scrolls when it physically cannot
        // fit (e.g. keyboard covering most of the sheet); the
        // cart-items list (Expanded) absorbs all shrinkage
        // first. The previous layout paired that Expanded
        // (flex 1) with a loose Flexible (flex 1) around the
        // summary, splitting the remaining height 50/50 — the
        // summary viewport was half the panel, so PAY NOW sat
        // below the fold at 540/600/720 px heights.
        final textScale = MediaQuery.textScalerOf(context).scale(1);
        final headerContent = _cart.isEmpty
            ? math.max(20.0, 24 * textScale)
            : math.max(40.0, 34 * textScale);
        final headerReserve = 24 + headerContent + 2 + 4;
        final summaryMaxHeight = panelHeight.isFinite
            ? math.max(0.0, panelHeight - headerReserve)
            : double.infinity;
        return _buildCartPanelBody(
          loc,
          theme,
          changeDue,
          compactSummary: compactSummary,
          summaryMaxHeight: summaryMaxHeight,
        );
      },
    );
  }

  Widget _buildCartPanelBody(
    AppLocalizations loc,
    ThemeData theme,
    double changeDue, {
    required bool compactSummary,
    required double summaryMaxHeight,
  }) {
    return Column(
      children: [
        // Cart Header
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // Phase E8 (finding F-1): the title
              // flexes and ellipsizes — in Arabic
              // this header row overflowed the fixed
              // cart once the Clear button appeared.
              Expanded(
                child: Row(
                  children: [
                    const Icon(Icons.shopping_cart_outlined, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${loc.t('cart')} (${_cart.length})',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_cart.isNotEmpty)
                // Clear-cart, labeled (user rule: no unlabeled
                // icons); no confirmation dialog (that is the
                // still-open F-8 item).
                TextButton.icon(
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: Text(loc.t('clearCart')),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.error,
                    backgroundColor: AppColors.errorContainer,
                    minimumSize: const Size(0, 40),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: () => setState(() => _cart.clear()),
                ),
            ],
          ),
        ),
        const Divider(height: 1),

        // Cart Items List
        Expanded(
          child: _cart.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.remove_shopping_cart_outlined,
                        size: 36,
                        color: AppColors.border,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        loc.t('cartEmpty'),
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    ],
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: _cart.length,
                  separatorBuilder: (context, index) =>
                      const Divider(height: 16),
                  itemBuilder: (context, index) {
                    final item = _cart[index];
                    final (tileBg, tileFg) = _tilePalette(index);
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: tileBg,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            Icons.medication,
                            size: 20,
                            color: tileFg,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.medicineName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                AppFormatters.currency(item.unitPrice),
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: AppColors.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              AppFormatters.currency(item.total),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _stepperButton(
                                  icon: Icons.remove,
                                  tooltip: loc.t('decreaseQuantity'),
                                  onPressed: () =>
                                      _updateQuantity(index, item.quantity - 1),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  child: Text(
                                    AppFormatters.quantity(item.quantity),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                _stepperButton(
                                  icon: Icons.add,
                                  tooltip: loc.t('increaseQuantity'),
                                  onPressed: () =>
                                      _updateQuantity(index, item.quantity + 1),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
        ),

        const Divider(height: 1),

        // Summary & Payment Section. Pinned at natural height
        // (shrink-wrapped) so PAY NOW is always on-screen; the
        // cart list above shrinks/scrolls first. Only when the
        // summary itself cannot fit the panel (cap computed in
        // _buildCartPanel, e.g. keyboard covering the sheet)
        // does it become scrollable instead of overflowing.
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: summaryMaxHeight),
          child: CustomScrollView(
            shrinkWrap: true,
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    compactSummary ? 10 : 16,
                    16,
                    compactSummary ? 10 : 16,
                  ),
                  child: Column(
                    children: [
                      // Phase E8 (finding F-1): labels flex
                      // and ellipsize so the value always
                      // fits — the Arabic grand-total row
                      // overflowed the fixed cart by 53 px
                      // on label + value alone.
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              '${loc.t('subtotal')}:',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(AppFormatters.currency(_subtotal)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      // C-5.2: the discount row is now
                      // always shown — a green zero when
                      // there is no discount (as in the
                      // reference); a real discount keeps
                      // the pre-C-5.2 '-amount' error style.
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              '${loc.t('discount')}:',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            _totalDiscount > 0
                                ? '-${AppFormatters.currency(_totalDiscount)}'
                                : AppFormatters.currency(_totalDiscount),
                            style: TextStyle(
                              color: _totalDiscount > 0
                                  ? AppColors.error
                                  : AppColors.success,
                              fontWeight: _totalDiscount > 0
                                  ? FontWeight.normal
                                  : FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: compactSummary ? 6 : 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              loc.t('grandTotal'),
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          Text(
                            AppFormatters.currency(_grandTotal),
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 18,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: compactSummary ? 8 : 14),
                      // Payment Method Selector
                      DropdownButtonFormField<PaymentMethod>(
                        // Phase E8 (finding F-12): without
                        // this, the dropdown's intrinsic
                        // item width (~307 px with the
                        // longest payment labels) overflows
                        // the compact cart's field box;
                        // expanded, the selected label
                        // ellipsizes inside the field.
                        isExpanded: true,
                        initialValue: _selectedPaymentMethod,
                        decoration: InputDecoration(
                          labelText: loc.t('paymentMethod'),
                          filled: true,
                          fillColor: AppColors.background,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: compactSummary ? 6 : 8,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: const BorderSide(
                              color: AppColors.border,
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: const BorderSide(
                              color: AppColors.border,
                            ),
                          ),
                        ),
                        items: PaymentMethod.values.map((m) {
                          String label;
                          switch (m) {
                            case PaymentMethod.cash:
                              label = loc.t('cash');
                              break;
                            case PaymentMethod.card:
                              label = loc.t('card');
                              break;
                            case PaymentMethod.bankTransfer:
                              label = loc.t('bankTransfer');
                              break;
                            case PaymentMethod.mobilePayment:
                              label = loc.t('mobilePayment');
                              break;
                            case PaymentMethod.other:
                              label = loc.t('other');
                              break;
                          }
                          return DropdownMenuItem(value: m, child: Text(label));
                        }).toList(),
                        onChanged: (val) {
                          if (val != null) {
                            setState(() => _selectedPaymentMethod = val);
                          }
                        },
                      ),
                      // C-7 (Feature 3): the customer's
                      // optional bank-transfer reference,
                      // shown ONLY for Bank Transfer and
                      // directly below the payment method
                      // selection. It identifies the
                      // customer's payment — it is never
                      // part of the staff PIN dialog.
                      if (_selectedPaymentMethod ==
                          PaymentMethod.bankTransfer) ...[
                        SizedBox(height: compactSummary ? 8 : 12),
                        TextField(
                          key: const ValueKey('transferReferenceField'),
                          controller: _transferReferenceController,
                          maxLength: 64,
                          decoration: InputDecoration(
                            labelText: loc.t('transferReferenceCode'),
                            hintText: loc.t('transferReferenceHint'),
                            prefixIcon: const Icon(Icons.receipt_long_outlined),
                            filled: true,
                            fillColor: AppColors.background,
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: compactSummary ? 6 : 8,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: const BorderSide(
                                color: AppColors.border,
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: const BorderSide(
                                color: AppColors.border,
                              ),
                            ),
                          ),
                        ),
                      ],
                      SizedBox(height: compactSummary ? 8 : 12),
                      TextField(
                        controller: _paidAmountController,
                        keyboardType: TextInputType.number,
                        // C-5.2: a rebuild on each keystroke
                        // keeps the change bar below live;
                        // checkout still parses the
                        // controller itself.
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: loc.t('paidAmount'),
                          hintText: AppFormatters.currency(_grandTotal),
                          filled: true,
                          fillColor: AppColors.background,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: compactSummary ? 6 : 8,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: const BorderSide(
                              color: AppColors.border,
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: const BorderSide(
                              color: AppColors.border,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: compactSummary ? 8 : 12),
                      // C-5.2 change bar (presentation
                      // only): live change due, computed
                      // at the top of build().
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: compactSummary ? 8 : 11,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.lightEmerald,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.subdirectory_arrow_left,
                              size: 18,
                              color: AppColors.deepEmerald,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                loc.t('change'),
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.deepEmerald,
                                ),
                              ),
                            ),
                            Text(
                              AppFormatters.currency(changeDue),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: AppColors.deepEmerald,
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: compactSummary ? 8 : 14),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: _cart.isEmpty || _isProcessing
                              ? null
                              : _handleCheckout,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.deepEmerald,
                            padding: EdgeInsets.symmetric(
                              vertical: compactSummary ? 12 : 16,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: _isProcessing
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.receipt_long_outlined,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      loc.t('payNow'),
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 15,
                                        letterSpacing: 0.5,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// The catalog column: search field, dosage-form filter
  /// strip and the product grid. Extracted verbatim from the
  /// desktop Row (C-10) so the mobile single-column layout
  /// hosts the SAME catalog — same stream, same stock map,
  /// same add-to-cart path; only the surrounding padding
  /// differs on phones.
  Widget _buildCatalog(
    AppLocalizations loc,
    ThemeData theme,
    String pharmacyId, {
    EdgeInsets padding = const EdgeInsets.all(20),
  }) {
    return Padding(
      padding: padding,
      child: Column(
        children: [
          // Search Bar — the exact pre-C-5.2 field,
          // controller, and behaviour; only the
          // chrome changed (white fill, rounder and
          // taller outline, green search icon).
          TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: loc.t('searchMedicineHint'),
              prefixIcon: const Icon(Icons.search, color: AppColors.primary),
              suffixIcon: _searchController.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      // Phase E8 (finding F-11):
                      // icon-only controls carry
                      // localized tooltips.
                      tooltip: loc.t('clear'),
                      onPressed: () {
                        _searchController.clear();
                        setState(() {});
                      },
                    )
                  : null,
              filled: true,
              fillColor: Colors.white,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 18,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: AppColors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: AppColors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(
                  color: AppColors.primary,
                  width: 2,
                ),
              ),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),

          // Medicines Grid / List
          Expanded(
            child: StreamBuilder<List<MedicineWithCategory>>(
              stream: _catalogStreamFor(pharmacyId),
              builder: (context, snapshot) {
                // Phase E4 (finding F-2): a catalog
                // stream error is an error state with
                // Retry, not an endless spinner.
                if (snapshot.hasError) {
                  return LoadErrorState(onRetry: _reloadCatalog);
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                final medicines = snapshot.data!;
                if (medicines.isEmpty) {
                  return Center(child: Text(loc.t('noMedicinesFound')));
                }

                // C-5.2: the dosage-form filter
                // strip sits over the loaded
                // snapshot. A selection whose form
                // no longer appears in the snapshot
                // falls back to 'All Products'
                // rather than trapping the cashier
                // on an empty grid.
                final forms = <String>{
                  for (final m in medicines) m.medicine.dosageForm,
                }.toList()..sort();
                final selectedForm =
                    (_selectedDosageForm != null &&
                        forms.contains(_selectedDosageForm))
                    ? _selectedDosageForm
                    : null;
                final displayed = selectedForm == null
                    ? medicines
                    : medicines
                          .where((m) => m.medicine.dosageForm == selectedForm)
                          .toList();

                return Column(
                  children: [
                    _buildFilterStrip(loc, forms, selectedForm),
                    const SizedBox(height: 12),
                    Expanded(
                      child: displayed.isEmpty
                          ? Center(child: Text(loc.t('noMedicinesFound')))
                          : FutureBuilder<Map<String, int>>(
                              future: _stockMapFutureFor(pharmacyId),
                              builder: (context, stockSnap) {
                                if (stockSnap.hasError) {
                                  return LoadErrorState(
                                    onRetry: _reloadStockMap,
                                  );
                                }
                                // Null while the ONE
                                // stock query is in
                                // flight: cells render a
                                // neutral placeholder
                                // and stay un-tappable —
                                // a medicine absent
                                // from a LOADED map has
                                // genuinely 0 sellable
                                // stock (Phase E4,
                                // finding F-6).
                                final stockMap = stockSnap.data;

                                // Phase E8 (finding
                                // F-1): columns derive
                                // from the width the
                                // grid actually gets
                                // (max-extent delegate)
                                // instead of a
                                // hard-coded 3 — at
                                // compact widths the
                                // grid drops to 2
                                // usable columns
                                // instead of 3 clipped
                                // ones.
                                return GridView.builder(
                                  gridDelegate:
                                      const SliverGridDelegateWithMaxCrossAxisExtent(
                                        maxCrossAxisExtent: 250,
                                        childAspectRatio: 1.55,
                                        crossAxisSpacing: 12,
                                        mainAxisSpacing: 12,
                                      ),
                                  itemCount: displayed.length,
                                  itemBuilder: (context, index) {
                                    final med = displayed[index];
                                    final stock = stockMap == null
                                        ? null
                                        : ScaledValueConverter.storageToQuantity(
                                            stockMap[med.medicine.id] ?? 0,
                                          );
                                    final hasStock = stock != null && stock > 0;
                                    final (tileBg, tileFg) = _tilePalette(
                                      index,
                                    );
                                    final strength = med.medicine.strength;
                                    final subLabel =
                                        (strength != null &&
                                            strength.isNotEmpty)
                                        ? strength
                                        : med.medicine.dosageForm;

                                    return Card(
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        // Loaded stock (even 0) stays
                                        // tappable so _addToCart can
                                        // explain an out-of-stock
                                        // refusal; only the loading
                                        // placeholder is inert.
                                        onTap: stock == null
                                            ? null
                                            : () => _addToCart(med, stock),
                                        child: Padding(
                                          padding: const EdgeInsets.all(12),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceBetween,
                                            children: [
                                              Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Container(
                                                    width: 44,
                                                    height: 44,
                                                    decoration: BoxDecoration(
                                                      color:
                                                          stock != null &&
                                                              !hasStock
                                                          ? AppColors.background
                                                          : tileBg,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            10,
                                                          ),
                                                    ),
                                                    child: Icon(
                                                      _dosageFormIcon(
                                                        med.medicine.dosageForm,
                                                      ),
                                                      size: 22,
                                                      color:
                                                          stock != null &&
                                                              !hasStock
                                                          ? AppColors.textMuted
                                                          : tileFg,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 10),
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          med.medicine.name,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold,
                                                                fontSize: 14,
                                                              ),
                                                        ),
                                                        const SizedBox(
                                                          height: 2,
                                                        ),
                                                        Text(
                                                          subLabel,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                                fontSize: 11,
                                                                color: AppColors
                                                                    .textMuted,
                                                              ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              // Phase E8
                                              // (finding
                                              // F-12): the
                                              // price +
                                              // stock-badge
                                              // row scales
                                              // DOWN as a
                                              // whole when
                                              // the cell or
                                              // the text
                                              // scale
                                              // squeezes
                                              // it, instead
                                              // of
                                              // overflowing
                                              // the
                                              // fixed-aspect
                                              // cell.
                                              FittedBox(
                                                fit: BoxFit.scaleDown,
                                                alignment: AlignmentDirectional
                                                    .centerStart,
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Text(
                                                      AppFormatters.currency(
                                                        ScaledValueConverter.storageToMoney(
                                                          med
                                                              .medicine
                                                              .sellingPrice,
                                                        ),
                                                      ),
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: theme
                                                            .colorScheme
                                                            .primary,
                                                        fontSize: 13,
                                                      ),
                                                    ),
                                                    Container(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 6,
                                                            vertical: 2,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: stock == null
                                                            ? AppColors
                                                                  .background
                                                            : hasStock
                                                            ? AppColors
                                                                  .successContainer
                                                            : AppColors
                                                                  .errorContainer,
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              4,
                                                            ),
                                                      ),
                                                      child: Text(
                                                        stock == null
                                                            ? '…'
                                                            : hasStock
                                                            ? '${loc.t('stockAvailable')} ${AppFormatters.quantity(stock)}'
                                                            : loc.t(
                                                                'emptyStock',
                                                              ),
                                                        style: TextStyle(
                                                          color: stock == null
                                                              ? AppColors
                                                                    .textMuted
                                                              : hasStock
                                                              ? AppColors
                                                                    .success
                                                              : AppColors.error,
                                                          fontSize: 10,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                        ),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 6),
                                                    Container(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 6,
                                                            vertical: 2,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: AppColors
                                                            .lightEmerald,
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              4,
                                                            ),
                                                      ),
                                                      child: Row(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: [
                                                          const Icon(
                                                            Icons.add,
                                                            size: 12,
                                                            color: AppColors
                                                                .deepEmerald,
                                                          ),
                                                          Text(
                                                            loc.t('cart'),
                                                            style: const TextStyle(
                                                              color: AppColors
                                                                  .deepEmerald,
                                                              fontSize: 10,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w700,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                );
                              },
                            ),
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

  /// C-10: the phone threshold for this page's AVAILABLE width.
  /// The shell's AppBreakpoints.mobile is a WINDOW width (it sizes
  /// the shell's chrome before any page exists); a page inside the
  /// shell only ever sees what is left, so the POS switches on its
  /// own LayoutBuilder width below the same 600 value.
  static const double _mobileWidth = 600;

  /// C-10 mobile: the pinned cart summary bar under the catalog.
  /// The end-side button carries the live item count and opens the
  /// cart sheet; the start side shows the live grand total. Every
  /// value comes from the same state the desktop cart panel reads.
  Widget _buildMobileCartBar(BuildContext context, AppLocalizations loc) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.border, width: 1)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      loc.t('grandTotal'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textMuted,
                      ),
                    ),
                    Text(
                      AppFormatters.currency(_grandTotal),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              ElevatedButton.icon(
                onPressed: () => _openCartSheet(context, loc),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.deepEmerald,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: const Icon(Icons.shopping_cart_outlined, size: 19),
                label: Text(
                  '${loc.t('cart')} (${_cart.length})',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// C-10 mobile: the cart as a modal bottom sheet (~85% of the
  /// screen height; scroll-controlled so the keyboard cannot
  /// cover the payment section). The sheet hosts the SAME cart
  /// panel as the desktop side pane — line items with steppers,
  /// payment method (including the bank-transfer reference
  /// field), paid amount, change bar, and the checkout button
  /// running the existing PIN-gated sale flow. The StatefulBuilder
  /// gives the sheet its own rebuilds, and the page's setState
  /// override keeps it in sync with cart state through
  /// [_cartSheetRefresh].
  void _openCartSheet(BuildContext context, AppLocalizations loc) {
    final theme = Theme.of(context);
    var sheetAlive = true;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            _cartSheetRefresh = () {
              if (sheetAlive) setSheetState(() {});
            };
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
              ),
              child: SizedBox(
                height: MediaQuery.sizeOf(sheetContext).height * 0.85,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 2),
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: AppColors.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Expanded(
                      child: SafeArea(
                        top: false,
                        child: _buildCartPanel(loc, theme, _changeDue),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      sheetAlive = false;
      _cartSheetRefresh = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final authState = ref.watch(authStateProvider);
    final pharmacyId = authState.currentPharmacy?.id ?? '';
    final loc = AppLocalizations.of(context);

    // C-5.2 change bar (presentation only): mirrors the checkout's
    // own fallback — an empty paid field means "paid in full", so
    // the change due is 0; an unparseable entry counts as 0 paid.
    // The checkout path still parses the controller itself.
    final changeDue = _changeDue;

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      // Phase E8 (finding F-1): the body adapts to its AVAILABLE
      // width (inside the shell the sidebar has already taken its
      // 250 px). The pre-E8 layout paired a fixed 380 px cart with a
      // fixed 3-column grid, so at the app's own 900×600 minimum the
      // catalog was squeezed into ~230 px of ~68 px cells and rows
      // overflowed — in Arabic at any width. Now the cart narrows
      // on compact widths and the grid derives its columns from the
      // width it actually gets (see the grid delegate below).
      // C-5.2 adds the header above the same Row; the cart-width
      // logic is unchanged.
      body: LayoutBuilder(
        builder: (context, constraints) {
          // C-10: below 600 px of AVAILABLE width the two-pane Row
          // cannot work — even the compact 300 px cart would leave
          // ~60 px of catalog at phone width — so the page switches
          // to a single column: the same header, the same catalog,
          // and a pinned cart bar that opens the same cart panel as
          // a bottom sheet. At 600 and above, the layout below is
          // exactly the pre-C-10 one.
          if (constraints.maxWidth < _mobileWidth) {
            return Column(
              children: [
                _buildHeader(
                  context,
                  loc,
                  authState,
                  showOffline: false,
                  compactHeader: true,
                ),
                Expanded(
                  child: _buildCatalog(
                    loc,
                    theme,
                    pharmacyId,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  ),
                ),
                _buildMobileCartBar(context, loc),
              ],
            );
          }
          final compact = AppBreakpoints.isCompactWidth(constraints.maxWidth);
          final cartWidth = compact ? 300.0 : 380.0;
          return Column(
            children: [
              _buildHeader(
                context,
                loc,
                authState,
                showOffline: constraints.maxWidth >= 1100,
              ),
              Expanded(
                child: Row(
                  children: [
                    // Left side: Medicine Catalog & Search
                    Expanded(
                      flex: 6,
                      child: _buildCatalog(loc, theme, pharmacyId),
                    ),

                    // Right side: Active Cart & Checkout Panel
                    Container(
                      width: cartWidth,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: BorderDirectional(
                          start: BorderSide(color: AppColors.border, width: 1),
                        ),
                      ),
                      child: _buildCartPanel(loc, theme, changeDue),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
