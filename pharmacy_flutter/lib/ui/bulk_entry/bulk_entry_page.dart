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
import '../../services/authorization_service.dart';
import '../../services/bulk_entry_service.dart';
import '../../services/pricing_service.dart';
import '../shared/error_messages.dart';
import '../shared/responsive.dart';
import 'spreadsheet_grid.dart';

/// Editable state of one category row (controllers and focus nodes
/// live as long as the row does; the row MODEL is rebuilt from them
/// at validation).
class _CategoryRowState {
  final name = TextEditingController();
  final nameFocus = FocusNode();

  void dispose() {
    name.dispose();
    nameFocus.dispose();
  }
}

/// Editable state of one medicine row. The category is an ordinary
/// text cell (C-4.11.2): the typed name is the source of truth and
/// [resolvedCategory] is derived from it at validation time by the
/// page's name resolution — never created from the text.
class _MedicineRowState {
  final name = TextEditingController();
  final category = TextEditingController();
  final genericName = TextEditingController();
  final brandName = TextEditingController();
  final manufacturer = TextEditingController();
  final strength = TextEditingController();
  final dosageForm = TextEditingController();
  final baseUnit = TextEditingController();
  final reorderLevel = TextEditingController();
  final barcode = TextEditingController();
  final notes = TextEditingController();

  final nameFocus = FocusNode();
  final categoryFocus = FocusNode();
  final genericNameFocus = FocusNode();
  final brandNameFocus = FocusNode();
  final manufacturerFocus = FocusNode();
  final strengthFocus = FocusNode();
  final dosageFormFocus = FocusNode();
  final baseUnitFocus = FocusNode();
  final statusFocus = FocusNode();
  final reorderLevelFocus = FocusNode();
  final barcodeFocus = FocusNode();
  final notesFocus = FocusNode();

  /// The category reference derived from the typed [category] text
  /// at the last validation (null before validation, when the text
  /// is empty, or when it could not be resolved).
  BulkCategoryRef? resolvedCategory;
  ControlledStatus status = ControlledStatus.otc;

  _MedicineRowState();

  _MedicineRowState.copyOf(_MedicineRowState other) {
    name.text = other.name.text;
    category.text = other.category.text;
    genericName.text = other.genericName.text;
    brandName.text = other.brandName.text;
    manufacturer.text = other.manufacturer.text;
    strength.text = other.strength.text;
    dosageForm.text = other.dosageForm.text;
    baseUnit.text = other.baseUnit.text;
    reorderLevel.text = other.reorderLevel.text;
    barcode.text = other.barcode.text;
    notes.text = other.notes.text;
    resolvedCategory = other.resolvedCategory;
    status = other.status;
  }

  /// Focus nodes in grid column order (actions column excluded —
  /// it has no focus node).
  List<FocusNode?> get focusGrid => [
    nameFocus,
    categoryFocus,
    genericNameFocus,
    brandNameFocus,
    manufacturerFocus,
    strengthFocus,
    dosageFormFocus,
    baseUnitFocus,
    statusFocus,
    reorderLevelFocus,
    barcodeFocus,
    notesFocus,
    null,
  ];

  BulkMedicineRow toRow() => BulkMedicineRow(
    name: name.text,
    genericName: genericName.text,
    brandName: brandName.text,
    manufacturer: manufacturer.text,
    strength: strength.text,
    dosageForm: dosageForm.text,
    baseUnit: baseUnit.text,
    category: resolvedCategory,
    prescriptionStatus: status,
    reorderLevel: reorderLevel.text,
    barcode: barcode.text,
    notes: notes.text,
  );

  void dispose() {
    for (final c in [
      name,
      category,
      genericName,
      brandName,
      manufacturer,
      strength,
      dosageForm,
      baseUnit,
      reorderLevel,
      barcode,
      notes,
    ]) {
      c.dispose();
    }
    for (final f in [
      nameFocus,
      categoryFocus,
      genericNameFocus,
      brandNameFocus,
      manufacturerFocus,
      strengthFocus,
      dosageFormFocus,
      baseUnitFocus,
      statusFocus,
      reorderLevelFocus,
      barcodeFocus,
      notesFocus,
    ]) {
      f.dispose();
    }
  }
}

/// Editable state of one batch row. The medicine is an ordinary
/// text cell (C-4.11.2): the typed name is the source of truth and
/// [resolvedMedicine] is derived from it at validation time by the
/// page's name resolution — never created from the text.
///
/// The cost field is the TOTAL purchase cost of the batch
/// (C-4.11); the grid's read-only unit-cost cell derives the
/// per-unit cost live via [tryUnitPurchasePriceStorage], the same
/// conversion validation applies.
class _BatchRowState {
  final medicine = TextEditingController();
  final batchNumber = TextEditingController();
  final quantity = TextEditingController();
  final totalPurchaseCost = TextEditingController();
  final expiryDate = TextEditingController();

  final medicineFocus = FocusNode();
  final batchNumberFocus = FocusNode();
  final quantityFocus = FocusNode();
  final totalPurchaseCostFocus = FocusNode();
  final expiryDateFocus = FocusNode();

  /// The medicine reference derived from the typed [medicine] text
  /// at the last validation (null before validation, when the text
  /// is empty, or when it could not be resolved).
  BulkMedicineRef? resolvedMedicine;

  _BatchRowState();

  _BatchRowState.copyOf(_BatchRowState other) {
    medicine.text = other.medicine.text;
    batchNumber.text = other.batchNumber.text;
    quantity.text = other.quantity.text;
    totalPurchaseCost.text = other.totalPurchaseCost.text;
    expiryDate.text = other.expiryDate.text;
    resolvedMedicine = other.resolvedMedicine;
  }

  /// Focus nodes in grid column order (unit-cost, status and
  /// actions columns have no focus node).
  List<FocusNode?> get focusGrid => [
    medicineFocus,
    batchNumberFocus,
    quantityFocus,
    totalPurchaseCostFocus,
    null,
    expiryDateFocus,
    null,
    null,
  ];

  BulkBatchRow toRow() => BulkBatchRow(
    medicine: resolvedMedicine,
    batchNumber: batchNumber.text,
    quantity: quantity.text,
    totalPurchaseCost: totalPurchaseCost.text,
    expiryDate: expiryDate.text,
  );

  void dispose() {
    for (final c in [
      medicine,
      batchNumber,
      quantity,
      totalPurchaseCost,
      expiryDate,
    ]) {
      c.dispose();
    }
    for (final f in [
      medicineFocus,
      batchNumberFocus,
      quantityFocus,
      totalPurchaseCostFocus,
      expiryDateFocus,
    ]) {
      f.dispose();
    }
  }
}

enum _GridKind { categories, medicines, batches }

/// A page-level name-resolution failure from the last validation
/// (C-4.11.2): the typed category/medicine text matched nothing
/// ([code] `unknownCategory` / `unknownMedicine`) or matched more
/// than one distinct record (`ambiguousCategory` /
/// `ambiguousMedicine`). Rendered through the `bulkResolve.<code>`
/// localization keys with [name] — the typed text — substituted.
/// The row's reference stays null, so the service plan marks the
/// row invalid and it is never committed.
class _ResolutionIssue {
  final String code;
  final String name;

  const _ResolutionIssue(this.code, this.name);
}

/// Native Combined Bulk Entry — spreadsheet workspace (C-4.11).
///
/// Two tabs over ONE session state (held here, above the tab view,
/// so switching tabs never loses an entry): Master Data (Categories
/// grid over Medicines grid) and Inventory Batches. Rows are edited
/// in spreadsheet grids, validated by [BulkEntryService]
/// (write-free), previewed, then committed in ONE transaction by
/// the same service. Entries are never cleared by validation or by
/// a commit: after saving, the user can correct rejected rows and
/// validate again — rows already saved come back as duplicates and
/// are skipped.
class BulkEntryPage extends ConsumerStatefulWidget {
  const BulkEntryPage({super.key});

  @override
  ConsumerState<BulkEntryPage> createState() => _BulkEntryPageState();
}

class _BulkEntryPageState extends ConsumerState<BulkEntryPage>
    with SingleTickerProviderStateMixin {
  final _categoryRows = <_CategoryRowState>[];
  final _medicineRows = <_MedicineRowState>[];
  final _batchRows = <_BatchRowState>[];

  List<Category> _existingCategories = [];
  List<Medicine> _existingMedicines = [];
  RoleName? _role;

  late final TabController _tabController;

  BulkEntryPlan? _plan;

  /// Name-resolution failures of the last validation, by row index
  /// (medicine rows / batch rows). Set together with [_plan] and
  /// cleared with it — any cell edit invalidates both.
  Map<int, _ResolutionIssue> _medicineResolutionIssues = const {};
  Map<int, _ResolutionIssue> _batchResolutionIssues = const {};

  /// The last plan's per-row results keyed by GRID row index
  /// (Feature A): fully-empty rows are excluded from the
  /// validate/commit pipeline, so plan positions no longer align
  /// with grid positions — these maps (and the filtered→grid index
  /// lists below) are the translation. Set and cleared together
  /// with [_plan].
  Map<int, BulkCategoryRowPlan> _categoryPlanByRow = const {};
  Map<int, BulkMedicineRowPlan> _medicinePlanByRow = const {};
  Map<int, BulkBatchRowPlan> _batchPlanByRow = const {};
  List<int> _planMedicineGridRows = const [];
  List<int> _planBatchGridRows = const [];

  /// Fully-empty rows excluded by the last validation, across all
  /// three grids. They are never sent to the service; the preview
  /// and the results dialog account for them as skipped.
  int _skippedEmptyRows = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    final first = _MedicineRowState();
    _watchMedicineName(first);
    _medicineRows.add(first);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadLookups());
  }

  /// Name controllers are watched so the page rebuilds as names
  /// are typed (the typed names are what the next validation
  /// resolves); batch quantity/total controllers are watched so
  /// the live unit-cost cell stays current; every other field
  /// merely invalidates the plan (through its onChanged).
  void _refresh() {
    if (mounted) setState(() {});
  }

  void _watchCategoryName(_CategoryRowState row) {
    row.name.addListener(_refresh);
  }

  void _watchMedicineName(_MedicineRowState row) {
    row.name.addListener(_refresh);
  }

  void _watchBatchCost(_BatchRowState row) {
    row.quantity.addListener(_refresh);
    row.totalPurchaseCost.addListener(_refresh);
  }

  @override
  void dispose() {
    _tabController.dispose();
    for (final r in _categoryRows) {
      r.name.removeListener(_refresh);
      r.dispose();
    }
    for (final r in _medicineRows) {
      r.name.removeListener(_refresh);
      r.dispose();
    }
    for (final r in _batchRows) {
      r.quantity.removeListener(_refresh);
      r.totalPurchaseCost.removeListener(_refresh);
      r.dispose();
    }
    super.dispose();
  }

  bool get _phone => MediaQuery.sizeOf(context).width < AppBreakpoints.mobile;

  /// Spreadsheet column width: narrower on phones so the first
  /// columns fit the viewport (the grid still scrolls horizontally
  /// for the rest, now with a visible scrollbar).
  double _colW(double desktop, double phone) => _phone ? phone : desktop;

  String get _actorId => ref.read(authStateProvider).currentUser?.id ?? '';

  String get _pharmacyId =>
      ref.read(authStateProvider).currentPharmacy?.id ?? '';

  Future<void> _loadLookups() async {
    try {
      final categories = await ref
          .read(categoryDaoProvider)
          .getAll(_pharmacyId);
      final medicines =
          (await ref.read(medicineDaoProvider).getAll(_pharmacyId))
              .map((e) => e.medicine)
              .toList();
      final role = await ref.read(currentUserRoleProvider.future);
      if (!mounted) return;
      setState(() {
        _existingCategories = categories;
        _existingMedicines = medicines;
        _role = role;
      });
    } catch (_) {
      // Lookup lists stay empty; validation in the service remains
      // authoritative and surfaces real errors.
    }
  }

  void _invalidatePlan() {
    if (_plan != null ||
        _medicineResolutionIssues.isNotEmpty ||
        _batchResolutionIssues.isNotEmpty ||
        _categoryPlanByRow.isNotEmpty ||
        _medicinePlanByRow.isNotEmpty ||
        _batchPlanByRow.isNotEmpty ||
        _skippedEmptyRows != 0) {
      setState(() {
        _plan = null;
        _medicineResolutionIssues = const {};
        _batchResolutionIssues = const {};
        _categoryPlanByRow = const {};
        _medicinePlanByRow = const {};
        _batchPlanByRow = const {};
        _planMedicineGridRows = const [];
        _planBatchGridRows = const [];
        _skippedEmptyRows = 0;
      });
    }
  }

  void _showError(Object error) {
    if (!mounted) return;
    final message = localizedErrorMessage(AppLocalizations.of(context), error);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.error),
    );
  }

  // ---------------------------------------------------------------------
  // Row operations
  // ---------------------------------------------------------------------

  void _addCategoryRow() {
    final row = _CategoryRowState();
    _watchCategoryName(row);
    setState(() => _categoryRows.add(row));
    _invalidatePlan();
  }

  void _duplicateCategoryRow(int index) {
    final copy = _CategoryRowState()
      ..name.text = _categoryRows[index].name.text;
    _watchCategoryName(copy);
    setState(() => _categoryRows.insert(index + 1, copy));
    _invalidatePlan();
  }

  void _removeCategoryRow(int index) {
    setState(() {
      final removed = _categoryRows.removeAt(index);
      removed.name.removeListener(_refresh);
      removed.dispose();
      // Medicine rows hold the category NAME as text (C-4.11.2):
      // nothing positional to remap — the next validation resolves
      // the text against the shifted session rows.
    });
    _invalidatePlan();
  }

  void _addMedicineRow() {
    final row = _MedicineRowState();
    _watchMedicineName(row);
    setState(() => _medicineRows.add(row));
    _invalidatePlan();
  }

  void _duplicateMedicineRow(int index) {
    final copy = _MedicineRowState.copyOf(_medicineRows[index]);
    _watchMedicineName(copy);
    setState(() => _medicineRows.insert(index + 1, copy));
    _invalidatePlan();
  }

  void _removeMedicineRow(int index) {
    setState(() {
      final removed = _medicineRows.removeAt(index);
      removed.name.removeListener(_refresh);
      removed.dispose();
      // Batch rows hold the medicine NAME as text (C-4.11.2):
      // nothing positional to remap — the next validation resolves
      // the text against the shifted session rows.
    });
    _invalidatePlan();
  }

  void _addBatchRow() {
    final row = _BatchRowState();
    _watchBatchCost(row);
    setState(() => _batchRows.add(row));
    _invalidatePlan();
  }

  void _duplicateBatchRow(int index) {
    final copy = _BatchRowState.copyOf(_batchRows[index]);
    _watchBatchCost(copy);
    setState(() => _batchRows.insert(index + 1, copy));
    _invalidatePlan();
  }

  void _removeBatchRow(int index) {
    setState(() {
      final removed = _batchRows.removeAt(index);
      removed.quantity.removeListener(_refresh);
      removed.totalPurchaseCost.removeListener(_refresh);
      removed.dispose();
    });
    _invalidatePlan();
  }

  // ---------------------------------------------------------------------
  // Bulk add (Feature A): append 100/200 empty rows in one action.
  // Existing row states are never touched — the new states are
  // appended to the same lists, watched like single-added rows,
  // and disposed through the same page dispose / row removal
  // paths as every other row.
  // ---------------------------------------------------------------------

  void _addManyCategoryRows(int count) {
    final rows = [for (var i = 0; i < count; i++) _CategoryRowState()];
    for (final row in rows) {
      _watchCategoryName(row);
    }
    setState(() => _categoryRows.addAll(rows));
    _invalidatePlan();
  }

  void _addManyMedicineRows(int count) {
    final rows = [for (var i = 0; i < count; i++) _MedicineRowState()];
    for (final row in rows) {
      _watchMedicineName(row);
    }
    setState(() => _medicineRows.addAll(rows));
    _invalidatePlan();
  }

  void _addManyBatchRows(int count) {
    final rows = [for (var i = 0; i < count; i++) _BatchRowState()];
    for (final row in rows) {
      _watchBatchCost(row);
    }
    setState(() => _batchRows.addAll(rows));
    _invalidatePlan();
  }

  // ---------------------------------------------------------------------
  // Fully-empty row detection (Feature A): a row whose every text
  // cell is blank/whitespace is excluded from the validate/commit
  // pipeline and counted as skipped. A partially-filled row is
  // never excluded — it goes through the existing validation
  // unchanged. (The medicine status dropdown is a defaulted enum,
  // not entered text, so it does not make a row non-empty.)
  // ---------------------------------------------------------------------

  static bool _allBlank(Iterable<TextEditingController> cells) =>
      cells.every((c) => c.text.trim().isEmpty);

  bool _categoryRowIsEmpty(_CategoryRowState row) =>
      row.name.text.trim().isEmpty;

  bool _medicineRowIsEmpty(_MedicineRowState row) => _allBlank([
    row.name,
    row.category,
    row.genericName,
    row.brandName,
    row.manufacturer,
    row.strength,
    row.dosageForm,
    row.baseUnit,
    row.reorderLevel,
    row.barcode,
    row.notes,
  ]);

  bool _batchRowIsEmpty(_BatchRowState row) => _allBlank([
    row.medicine,
    row.batchNumber,
    row.quantity,
    row.totalPurchaseCost,
    row.expiryDate,
  ]);

  // ---------------------------------------------------------------------
  // Spreadsheet interactions: Enter-to-append and paste distribution
  // ---------------------------------------------------------------------

  List<List<FocusNode?>> _focusGridFor(_GridKind kind) {
    return switch (kind) {
      _GridKind.categories => [
        for (final r in _categoryRows) [r.nameFocus, null],
      ],
      _GridKind.medicines => [for (final r in _medicineRows) r.focusGrid],
      _GridKind.batches => [for (final r in _batchRows) r.focusGrid],
    };
  }

  /// Enter pressed on a grid's last row: append a row of that grid,
  /// then focus the same column of the new row once it is built.
  void _enterOnLastRow(_GridKind kind, int column) {
    switch (kind) {
      case _GridKind.categories:
        _addCategoryRow();
      case _GridKind.medicines:
        _addMedicineRow();
      case _GridKind.batches:
        _addBatchRow();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final grid = _focusGridFor(kind);
      if (grid.isEmpty) return;
      final lastRow = grid.last;
      if (column >= 0 && column < lastRow.length) {
        lastRow[column]?.requestFocus();
      }
    });
  }

  /// Distributes clipboard text (TSV: tab-separated columns,
  /// newline-separated rows) into a grid starting at the focused
  /// cell. Text cells take the value verbatim — including the
  /// category and medicine name cells (C-4.11.2), whose text is
  /// resolved to references at validation; the status dropdown
  /// cell takes it only when it matches an option; the batch expiry
  /// cell only when it is a strict yyyy-MM-dd date; read-only,
  /// status and actions cells are skipped (the value is consumed
  /// positionally, as in a spreadsheet paste). A single-cell
  /// clipboard inserts at the focused text cell's cursor instead of
  /// replacing the cell.
  void _distributePaste(
    _GridKind kind,
    int startRow,
    int startColumn,
    String text,
  ) {
    var lines = text.split(RegExp(r'\r\n|\r|\n'));
    if (lines.isNotEmpty && lines.last.isEmpty) {
      lines = lines.sublist(0, lines.length - 1);
    }
    if (lines.isEmpty) return;
    final cells = [for (final line in lines) line.split('\t')];
    final singleCell = cells.length == 1 && cells.first.length == 1;
    final loc = AppLocalizations.of(context);
    setState(() {
      for (var r = 0; r < cells.length; r++) {
        for (var c = 0; c < cells[r].length; c++) {
          _applyPasteCell(
            kind,
            startRow + r,
            startColumn + c,
            cells[r][c],
            loc,
            insertAtCursor: singleCell,
          );
        }
      }
    });
    _invalidatePlan();
  }

  void _applyPasteCell(
    _GridKind kind,
    int row,
    int column,
    String value,
    AppLocalizations loc, {
    required bool insertAtCursor,
  }) {
    void text(TextEditingController controller) =>
        _setCellText(controller, value, insertAtCursor);
    switch (kind) {
      case _GridKind.categories:
        if (row < 0 || row >= _categoryRows.length) return;
        if (column == 0) text(_categoryRows[row].name);
      case _GridKind.medicines:
        if (row < 0 || row >= _medicineRows.length) return;
        final r = _medicineRows[row];
        switch (column) {
          case 0:
            text(r.name);
          case 1:
            text(r.category);
          case 2:
            text(r.genericName);
          case 3:
            text(r.brandName);
          case 4:
            text(r.manufacturer);
          case 5:
            text(r.strength);
          case 6:
            text(r.dosageForm);
          case 7:
            text(r.baseUnit);
          case 8:
            final status = _matchStatus(value, loc);
            if (status != null) r.status = status;
          case 9:
            text(r.reorderLevel);
          case 10:
            text(r.barcode);
          case 11:
            text(r.notes);
        }
      case _GridKind.batches:
        if (row < 0 || row >= _batchRows.length) return;
        final r = _batchRows[row];
        switch (column) {
          case 0:
            text(r.medicine);
          case 1:
            text(r.batchNumber);
          case 2:
            text(r.quantity);
          case 3:
            text(r.totalPurchaseCost);
          case 5:
            if (_isStrictDate(value.trim())) text(r.expiryDate);
        }
    }
  }

  void _setCellText(
    TextEditingController controller,
    String value,
    bool insertAtCursor,
  ) {
    if (!insertAtCursor) {
      controller.text = value;
      return;
    }
    final text = controller.text;
    final selection = controller.selection;
    final start = selection.isValid
        ? selection.start.clamp(0, text.length)
        : text.length;
    final end = selection.isValid
        ? selection.end.clamp(start, text.length)
        : text.length;
    controller.value = TextEditingValue(
      text: text.replaceRange(start, end, value),
      selection: TextSelection.collapsed(offset: start + value.length),
    );
  }

  ControlledStatus? _matchStatus(String raw, AppLocalizations loc) {
    final needle = raw.trim().toLowerCase();
    if (needle.isEmpty) return null;
    for (final s in ControlledStatus.values) {
      if (loc.t(s.localizationKey).toLowerCase() == needle ||
          s.name.toLowerCase() == needle) {
        return s;
      }
    }
    return null;
  }

  /// The service's strict expiry rule (regex shape AND a real
  /// calendar round-trip), mirrored for paste acceptance.
  bool _isStrictDate(String value) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return false;
    final parsed = DateTime.tryParse(value);
    return parsed != null && dateToExpiryString(parsed) == value;
  }

  // ---------------------------------------------------------------------
  // Name resolution (C-4.11.2): typed text -> sealed references
  // ---------------------------------------------------------------------

  /// The service's name normalization, mirrored: trim + casefold.
  static String _foldName(String value) => value.trim().toLowerCase();

  /// Resolves a medicine row's typed category text to a reference.
  /// Returns the reference (or null) and, on failure, the
  /// resolution-issue code. Rules:
  /// * empty text -> (null, null): the service's required-field
  ///   issue covers it, unchanged;
  /// * an existing category wins over session rows sharing the
  ///   folded name (the service plans such a session row as
  ///   matched-existing, so this is unambiguous);
  /// * two or more DISTINCT existing categories sharing the folded
  ///   name -> ambiguous;
  /// * otherwise the FIRST session row with the folded name — even
  ///   when that row is itself invalid, so the service reports its
  ///   sessionCategoryInvalid chain as before;
  /// * no match anywhere -> unknown. Text NEVER creates a category.
  /// [sessionIndex] maps grid row index → position in the
  /// filtered input list sent to the service (Feature A: empty
  /// rows are excluded, so session references must point at the
  /// filtered positions). A session row matched by a non-empty
  /// name is itself non-empty, so it is always present in the map.
  (BulkCategoryRef?, String?) _resolveCategoryText(
    String rawText,
    Map<int, int> sessionIndex,
  ) {
    final needle = _foldName(rawText);
    if (needle.isEmpty) return (null, null);
    final existing = [
      for (final c in _existingCategories)
        if (_foldName(c.name) == needle) c,
    ];
    if (existing.length > 1) return (null, 'ambiguousCategory');
    if (existing.length == 1) {
      return (ExistingCategoryRef(existing.single.id), null);
    }
    for (var j = 0; j < _categoryRows.length; j++) {
      if (_foldName(_categoryRows[j].name.text) == needle) {
        final filtered = sessionIndex[j];
        if (filtered != null) return (SessionCategoryRef(filtered), null);
      }
    }
    return (null, 'unknownCategory');
  }

  /// Resolves a batch row's typed medicine text to a reference,
  /// mirroring the service's identifier rule: matches are counted
  /// across existing medicines AND session medicine rows by folded
  /// name. Exactly one match resolves; none is unknown; more than
  /// one is ambiguous — batch rows carry no strength/dosageForm
  /// disambiguator state in the grid, so a shared name is never
  /// guessed. A session row matches by name even when it is itself
  /// invalid, so the service reports its sessionMedicineInvalid
  /// chain as before. Text NEVER creates a medicine.
  /// [sessionIndex] maps grid row index → filtered input
  /// position, as in [_resolveCategoryText].
  (BulkMedicineRef?, String?) _resolveMedicineText(
    String rawText,
    Map<int, int> sessionIndex,
  ) {
    final needle = _foldName(rawText);
    if (needle.isEmpty) return (null, null);
    final existing = [
      for (final m in _existingMedicines)
        if (_foldName(m.name) == needle) m,
    ];
    final session = [
      for (var j = 0; j < _medicineRows.length; j++)
        if (_foldName(_medicineRows[j].name.text) == needle) j,
    ];
    if (existing.isEmpty && session.isEmpty) {
      return (null, 'unknownMedicine');
    }
    if (existing.length + session.length > 1) {
      return (null, 'ambiguousMedicine');
    }
    if (existing.isNotEmpty) {
      return (ExistingMedicineRef(existing.single.id), null);
    }
    final filtered = sessionIndex[session.single];
    if (filtered == null) return (null, 'unknownMedicine');
    return (SessionMedicineRef(filtered), null);
  }

  String _resolutionText(AppLocalizations loc, _ResolutionIssue issue) {
    return loc.t('bulkResolve.${issue.code}').replaceAll('{name}', issue.name);
  }

  /// The row's plan issues as shown next to a resolution issue: the
  /// service's generic required-field issue for the same field is
  /// dropped — the resolution text explains that exact problem.
  List<BulkIssue> _visibleIssues(
    List<BulkIssue> issues,
    String field,
    bool hasResolutionIssue,
  ) {
    if (!hasResolutionIssue) return issues;
    return [
      for (final issue in issues)
        if (!(issue.code == 'fieldMissing' && issue.field == field)) issue,
    ];
  }

  // ---------------------------------------------------------------------
  // Validate / commit workflow
  // ---------------------------------------------------------------------

  Future<void> _validate() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      // Feature A: fully-empty rows are excluded HERE, at the
      // row→input mapping — they never reach the service, are
      // never written, and are counted as skipped. Partially
      // filled rows are always included and validated unchanged.
      final includedCategories = <int>[
        for (var i = 0; i < _categoryRows.length; i++)
          if (!_categoryRowIsEmpty(_categoryRows[i])) i,
      ];
      final includedMedicines = <int>[
        for (var i = 0; i < _medicineRows.length; i++)
          if (!_medicineRowIsEmpty(_medicineRows[i])) i,
      ];
      final includedBatches = <int>[
        for (var i = 0; i < _batchRows.length; i++)
          if (!_batchRowIsEmpty(_batchRows[i])) i,
      ];
      final categoryFilteredIndex = <int, int>{
        for (var f = 0; f < includedCategories.length; f++)
          includedCategories[f]: f,
      };
      final medicineFilteredIndex = <int, int>{
        for (var f = 0; f < includedMedicines.length; f++)
          includedMedicines[f]: f,
      };
      final skippedEmpty =
          (_categoryRows.length - includedCategories.length) +
          (_medicineRows.length - includedMedicines.length) +
          (_batchRows.length - includedBatches.length);

      // Derive the sealed references from the typed names BEFORE
      // the plan is built (C-4.11.2). Resolution failures are kept
      // as page-level issues alongside the plan, keyed by GRID row
      // index. Excluded rows get no reference.
      for (final row in _medicineRows) {
        row.resolvedCategory = null;
      }
      for (final row in _batchRows) {
        row.resolvedMedicine = null;
      }
      final medicineIssues = <int, _ResolutionIssue>{};
      for (final i in includedMedicines) {
        final row = _medicineRows[i];
        final (ref, code) = _resolveCategoryText(
          row.category.text,
          categoryFilteredIndex,
        );
        row.resolvedCategory = ref;
        if (code != null) {
          medicineIssues[i] = _ResolutionIssue(code, row.category.text.trim());
        }
      }
      final batchIssues = <int, _ResolutionIssue>{};
      for (final i in includedBatches) {
        final row = _batchRows[i];
        final (ref, code) = _resolveMedicineText(
          row.medicine.text,
          medicineFilteredIndex,
        );
        row.resolvedMedicine = ref;
        if (code != null) {
          batchIssues[i] = _ResolutionIssue(code, row.medicine.text.trim());
        }
      }
      final plan = await ref
          .read(bulkEntryServiceProvider)
          .validate(
            _actorId,
            categories: [
              for (final i in includedCategories)
                BulkCategoryRow(name: _categoryRows[i].name.text),
            ],
            medicines: [
              for (final i in includedMedicines) _medicineRows[i].toRow(),
            ],
            batches: [for (final i in includedBatches) _batchRows[i].toRow()],
          );
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _medicineResolutionIssues = medicineIssues;
        _batchResolutionIssues = batchIssues;
        // Translate the plan's filtered positions back to grid
        // rows for the cell/footer builders and the results
        // dialog.
        _categoryPlanByRow = {
          for (final rp in plan.categoryRows)
            if (rp.rowIndex >= 0 && rp.rowIndex < includedCategories.length)
              includedCategories[rp.rowIndex]: rp,
        };
        _medicinePlanByRow = {
          for (final rp in plan.medicines)
            if (rp.rowIndex >= 0 && rp.rowIndex < includedMedicines.length)
              includedMedicines[rp.rowIndex]: rp,
        };
        _batchPlanByRow = {
          for (final rp in plan.batches)
            if (rp.rowIndex >= 0 && rp.rowIndex < includedBatches.length)
              includedBatches[rp.rowIndex]: rp,
        };
        _planMedicineGridRows = includedMedicines;
        _planBatchGridRows = includedBatches;
        _skippedEmptyRows = skippedEmpty;
      });
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _batchesBlocked {
    final plan = _plan;
    if (plan == null || plan.readyBatches == 0) return false;
    final role = _role;
    return role == null ||
        !AuthorizationService.roleCan(role, Permission.importBatches);
  }

  Future<void> _commit() async {
    final plan = _plan;
    if (_busy || plan == null || plan.committableCount == 0) return;
    if (_batchesBlocked) return;
    // The resolution issues belong to this plan; capture them
    // before the state is cleared for the results dialog. The
    // filtered→grid index lists and the skipped-empty count
    // belong to the plan too (Feature A).
    final medicineIssues = _medicineResolutionIssues;
    final batchIssues = _batchResolutionIssues;
    final medicineGridRows = _planMedicineGridRows;
    final batchGridRows = _planBatchGridRows;
    final skippedEmpty = _skippedEmptyRows;
    setState(() => _busy = true);
    try {
      final summary = await ref
          .read(bulkEntryServiceProvider)
          .commit(_actorId, plan);
      if (!mounted) return;
      setState(() {
        _plan = null;
        _medicineResolutionIssues = const {};
        _batchResolutionIssues = const {};
        _categoryPlanByRow = const {};
        _medicinePlanByRow = const {};
        _batchPlanByRow = const {};
        _planMedicineGridRows = const [];
        _planBatchGridRows = const [];
        _skippedEmptyRows = 0;
      });
      await _loadLookups();
      if (!mounted) return;
      _showResults(
        plan,
        summary,
        medicineIssues,
        batchIssues,
        medicineGridRows: medicineGridRows,
        batchGridRows: batchGridRows,
        skippedEmptyRows: skippedEmpty,
      );
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showResults(
    BulkEntryPlan plan,
    BulkEntrySummary summary,
    Map<int, _ResolutionIssue> medicineIssues,
    Map<int, _ResolutionIssue> batchIssues, {
    required List<int> medicineGridRows,
    required List<int> batchGridRows,
    required int skippedEmptyRows,
  }) {
    final loc = AppLocalizations.of(context);
    final rejectedMedicines = plan.medicines
        .where((r) => r.status != BulkRowStatus.ready)
        .toList();
    final rejectedBatches = plan.batches
        .where((r) => r.status != BulkRowStatus.ready)
        .toList();
    // Plan row indices are filtered positions (Feature A); the
    // dialog reports GRID row numbers, which is what the user
    // sees in the editor.
    int medicineGridRow(int filteredIndex) =>
        filteredIndex >= 0 && filteredIndex < medicineGridRows.length
        ? medicineGridRows[filteredIndex]
        : filteredIndex;
    int batchGridRow(int filteredIndex) =>
        filteredIndex >= 0 && filteredIndex < batchGridRows.length
        ? batchGridRows[filteredIndex]
        : filteredIndex;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(loc.t('bulkResultTitle')),
        content: SizedBox(
          width: clampedDialogWidth(ctx, 520),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _countLine(
                  loc.t('bulkCreatedMedicines'),
                  summary.medicinesCreated,
                ),
                _countLine(
                  loc.t('bulkCreatedCategories'),
                  summary.categoriesCreated,
                ),
                _countLine(loc.t('bulkCreatedBatches'), summary.batchesCreated),
                _countLine(
                  loc.t('bulkDuplicatesSkipped'),
                  summary.duplicatesSkipped,
                ),
                _countLine(
                  loc.t('bulkPotentialsSkipped'),
                  summary.potentialsSkipped,
                ),
                _countLine(loc.t('bulkRejectedRows'), summary.rejectedRows),
                if (skippedEmptyRows > 0)
                  _countLine(loc.t('bulkEmptyRowsSkipped'), skippedEmptyRows),
                const SizedBox(height: 8),
                Text(
                  loc.t('bulkResultNote'),
                  style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                ),
                if (rejectedMedicines.isNotEmpty ||
                    rejectedBatches.isNotEmpty) ...[
                  const Divider(),
                  for (final row in rejectedMedicines)
                    _resultRowLine(
                      loc,
                      '${loc.t('bulkMedicineRow')} '
                      '${medicineGridRow(row.rowIndex) + 1}',
                      row.status,
                      row.displayName,
                      _visibleIssues(
                        row.issues,
                        'category',
                        medicineIssues.containsKey(
                          medicineGridRow(row.rowIndex),
                        ),
                      ),
                      resolution: medicineIssues[medicineGridRow(row.rowIndex)],
                    ),
                  for (final row in rejectedBatches)
                    _resultRowLine(
                      loc,
                      '${loc.t('bulkBatchRow')} '
                      '${batchGridRow(row.rowIndex) + 1}',
                      row.status,
                      row.displayName,
                      _visibleIssues(
                        row.issues,
                        'medicine',
                        batchIssues.containsKey(batchGridRow(row.rowIndex)),
                      ),
                      resolution: batchIssues[batchGridRow(row.rowIndex)],
                    ),
                ],
              ],
            ),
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

  Widget _resultRowLine(
    AppLocalizations loc,
    String label,
    BulkRowStatus status,
    String title,
    List<BulkIssue> issues, {
    _ResolutionIssue? resolution,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$label — ${_statusLabel(loc, status)}'
            '${title.isNotEmpty ? ' — $title' : ''}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          if (resolution != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 12),
              child: Text(
                _resolutionText(loc, resolution),
                style: TextStyle(color: AppColors.textMuted, fontSize: 12),
              ),
            ),
          for (final issue in issues)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 12),
              child: Text(
                _issueText(loc, issue),
                style: TextStyle(color: AppColors.textMuted, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Shared small widgets
  // ---------------------------------------------------------------------

  Widget _countLine(String label, int count) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(label)),
          const SizedBox(width: 12),
          Text('$count', style: const TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _textLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(label)),
          const SizedBox(width: 12),
          Text(value, style: const TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  String _statusLabel(AppLocalizations loc, BulkRowStatus status) {
    return switch (status) {
      BulkRowStatus.ready => loc.t('bulkStatusReady'),
      BulkRowStatus.duplicate => loc.t('bulkStatusDuplicate'),
      BulkRowStatus.potentialDuplicate => loc.t('bulkStatusPotential'),
      BulkRowStatus.invalid => loc.t('bulkStatusInvalid'),
    };
  }

  String _issueText(AppLocalizations loc, BulkIssue issue) {
    final base = loc.t('bulkIssue.${issue.code}');
    final detail = issue.detail;
    return detail != null ? '$base ($detail)' : base;
  }

  Widget _statusChip(AppLocalizations loc, BulkRowStatus status) {
    final (Color bg, Color fg) = switch (status) {
      BulkRowStatus.ready => (AppColors.successContainer, AppColors.success),
      BulkRowStatus.duplicate => (AppColors.background, AppColors.textMuted),
      BulkRowStatus.potentialDuplicate => (
        AppColors.warningContainer,
        AppColors.warningText,
      ),
      // The invalid tint stays Colors.red.shade50: it is the grid's
      // pinned error tint family (see _errorTint).
      BulkRowStatus.invalid => (Colors.red.shade50, AppColors.error),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        _statusLabel(loc, status),
        style: TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _issuesFooter(AppLocalizations loc, List<BulkIssue> issues) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final issue in issues)
          Text(
            _issueText(loc, issue),
            style: TextStyle(color: AppColors.error, fontSize: 12),
          ),
      ],
    );
  }

  Set<String> _errorFields(List<BulkIssue> issues) => {
    for (final issue in issues)
      if (issue.field != null) issue.field!,
  };

  // ---------------------------------------------------------------------
  // Grid cells
  // ---------------------------------------------------------------------

  static final Color _errorTint = Colors.red.shade50;

  Widget _textCell({
    required TextEditingController controller,
    required FocusNode focusNode,
    required bool hasError,
  }) {
    return Container(
      decoration: BoxDecoration(color: hasError ? _errorTint : null),
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        decoration: const InputDecoration(
          isDense: true,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 11),
        ),
        onChanged: (_) => _invalidatePlan(),
      ),
    );
  }

  Widget _dropdownCell<T>({
    required T? value,
    required FocusNode focusNode,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
    required bool hasError,
  }) {
    return Container(
      decoration: BoxDecoration(color: hasError ? _errorTint : null),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: DropdownButtonFormField<T>(
        isExpanded: true,
        initialValue: value,
        focusNode: focusNode,
        decoration: const InputDecoration(
          isDense: true,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(vertical: 4),
        ),
        items: items,
        onChanged: onChanged,
      ),
    );
  }

  Widget _actionsCell({
    required AppLocalizations loc,
    required VoidCallback onDuplicate,
    required VoidCallback onRemove,
  }) {
    // Phone cards: labelled buttons, never icon-only.
    if (_phone) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.copy_outlined, size: 16),
              label: Text(loc.t('bulkDuplicateRow')),
              onPressed: onDuplicate,
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.delete_outline, size: 16),
              label: Text(loc.t('bulkRemoveRow')),
              style: OutlinedButton.styleFrom(foregroundColor: AppColors.error),
              onPressed: onRemove,
            ),
          ],
        ),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          icon: const Icon(Icons.copy_outlined, size: 18),
          tooltip: loc.t('bulkDuplicateRow'),
          onPressed: onDuplicate,
        ),
        IconButton(
          icon: const Icon(Icons.delete_outline, size: 18),
          tooltip: loc.t('bulkRemoveRow'),
          onPressed: onRemove,
        ),
      ],
    );
  }

  Widget _gridCard({
    required AppLocalizations loc,
    required IconData icon,
    required String title,
    required int count,
    required VoidCallback onAdd,
    required ValueChanged<int> onAddMany,
    required Key addManyKey,
    required Widget child,
  }) {
    final titleRow = Row(
      children: [
        Icon(icon, size: 20),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            '$count',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ],
    );
    final actionsRow = Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton.icon(
          icon: const Icon(Icons.add, size: 18),
          label: Text(loc.t('bulkAddRow')),
          style: TextButton.styleFrom(foregroundColor: AppColors.primary),
          onPressed: onAdd,
        ),
        const SizedBox(width: 4),
        // Feature A: bulk-add selector — appends 100 or
        // 200 empty rows in one action. The numerals need
        // no translation; the tooltip reuses the add-row
        // key. (A dedicated label key is listed as missing
        // in the milestone report.)
        PopupMenuButton<int>(
          key: addManyKey,
          tooltip: loc.t('bulkAddRow'),
          onSelected: onAddMany,
          itemBuilder: (context) => const [
            PopupMenuItem<int>(value: 100, child: Text('100')),
            PopupMenuItem<int>(value: 200, child: Text('200')),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add, size: 18, color: AppColors.primary),
                const SizedBox(width: 4),
                Text(
                  '100 / 200',
                  style: TextStyle(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Icon(Icons.arrow_drop_down, size: 18, color: AppColors.primary),
              ],
            ),
          ),
        ),
      ],
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: EdgeInsets.all(_phone ? 12 : 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Phone widths: title + count + Add row + 100/200 do
            // not share one row (right overflow, buttons half
            // hidden); actions move to their own row.
            if (_phone) ...[
              titleRow,
              const SizedBox(height: 4),
              actionsRow,
            ] else
              Row(
                children: [
                  Expanded(child: titleRow),
                  actionsRow,
                ],
              ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Tab A grids: Categories + Medicines
  // ---------------------------------------------------------------------

  Widget _categoriesGrid(AppLocalizations loc) {
    return _gridCard(
      loc: loc,
      icon: Icons.category_outlined,
      title: loc.t('bulkSectionCategories'),
      count: _categoryRows.length,
      onAdd: _addCategoryRow,
      onAddMany: _addManyCategoryRows,
      addManyKey: const ValueKey('bulk-add-many-categories'),
      child: _categoryRows.isEmpty
          ? Text(loc.t('bulkNoRows'))
          : SpreadsheetGrid(
              columns: [
                SpreadsheetColumn(
                  title: loc.t('bulkCategoryName'),
                  width: _colW(420, 170),
                ),
                SpreadsheetColumn(title: loc.t('bulkActions'), width: 96),
              ],
              rowCount: _categoryRows.length,
              focusNodes: _focusGridFor(_GridKind.categories),
              onEnterOnLastRow: (col) =>
                  _enterOnLastRow(_GridKind.categories, col),
              onPaste: (row, col, text) =>
                  _distributePaste(_GridKind.categories, row, col, text),
              cellBuilder: (context, row, column) {
                final state = _categoryRows[row];
                final rowPlan = _categoryPlanByRow[row];
                return switch (column) {
                  0 => _textCell(
                    controller: state.name,
                    focusNode: state.nameFocus,
                    hasError:
                        rowPlan != null &&
                        _errorFields(rowPlan.issues).contains('name'),
                  ),
                  _ => _actionsCell(
                    loc: loc,
                    onDuplicate: () => _duplicateCategoryRow(row),
                    onRemove: () => _removeCategoryRow(row),
                  ),
                };
              },
              rowFooterBuilder: (context, row) {
                final rowPlan = _categoryPlanByRow[row];
                if (rowPlan == null) return null;
                final children = <Widget>[];
                if (rowPlan.status == BulkCategoryRowStatus.matchedExisting) {
                  children.add(
                    Text(
                      loc.t('bulkExistingCategory'),
                      style: TextStyle(
                        color: AppColors.info,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  );
                }
                if (rowPlan.issues.isNotEmpty) {
                  children.add(_issuesFooter(loc, rowPlan.issues));
                }
                if (children.isEmpty) return null;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: children,
                );
              },
            ),
    );
  }

  Widget _medicinesGrid(AppLocalizations loc) {
    return _gridCard(
      loc: loc,
      icon: Icons.medication_outlined,
      title: loc.t('bulkSectionMedicines'),
      count: _medicineRows.length,
      onAdd: _addMedicineRow,
      onAddMany: _addManyMedicineRows,
      addManyKey: const ValueKey('bulk-add-many-medicines'),
      child: _medicineRows.isEmpty
          ? Text(loc.t('bulkNoRows'))
          : SpreadsheetGrid(
              columns: [
                SpreadsheetColumn(
                  title: loc.t('medicineName'),
                  width: _colW(220, 170),
                ),
                SpreadsheetColumn(
                  title: loc.t('category'),
                  width: _colW(220, 150),
                ),
                SpreadsheetColumn(
                  title: loc.t('genericName'),
                  width: _colW(170, 130),
                ),
                SpreadsheetColumn(
                  title: loc.t('brandName'),
                  width: _colW(170, 130),
                ),
                SpreadsheetColumn(
                  title: loc.t('manufacturer'),
                  width: _colW(170, 130),
                ),
                SpreadsheetColumn(
                  title: loc.t('strength'),
                  width: _colW(110, 90),
                ),
                SpreadsheetColumn(
                  title: loc.t('dosageForm'),
                  width: _colW(130, 110),
                ),
                SpreadsheetColumn(
                  title: loc.t('baseUnit'),
                  width: _colW(110, 90),
                ),
                SpreadsheetColumn(
                  title: loc.t('regulation'),
                  width: _colW(170, 150),
                ),
                SpreadsheetColumn(
                  title: loc.t('reorderLevel'),
                  width: _colW(120, 100),
                ),
                SpreadsheetColumn(
                  title: loc.t('barcode'),
                  width: _colW(150, 120),
                ),
                SpreadsheetColumn(
                  title: loc.t('notes'),
                  width: _colW(220, 150),
                ),
                SpreadsheetColumn(title: loc.t('bulkActions'), width: 96),
              ],
              rowCount: _medicineRows.length,
              focusNodes: _focusGridFor(_GridKind.medicines),
              editorOwnedKeyColumns: const {8},
              onEnterOnLastRow: (col) =>
                  _enterOnLastRow(_GridKind.medicines, col),
              onPaste: (row, col, text) =>
                  _distributePaste(_GridKind.medicines, row, col, text),
              cellBuilder: (context, row, column) {
                final state = _medicineRows[row];
                final rowPlan = _medicinePlanByRow[row];
                final errors = rowPlan == null
                    ? const <String>{}
                    : _errorFields(rowPlan.issues);
                bool err(String field) => errors.contains(field);
                return switch (column) {
                  0 => _textCell(
                    controller: state.name,
                    focusNode: state.nameFocus,
                    hasError: err('name'),
                  ),
                  1 => _textCell(
                    controller: state.category,
                    focusNode: state.categoryFocus,
                    hasError: err('category'),
                  ),
                  2 => _textCell(
                    controller: state.genericName,
                    focusNode: state.genericNameFocus,
                    hasError: false,
                  ),
                  3 => _textCell(
                    controller: state.brandName,
                    focusNode: state.brandNameFocus,
                    hasError: false,
                  ),
                  4 => _textCell(
                    controller: state.manufacturer,
                    focusNode: state.manufacturerFocus,
                    hasError: false,
                  ),
                  5 => _textCell(
                    controller: state.strength,
                    focusNode: state.strengthFocus,
                    hasError: false,
                  ),
                  6 => _textCell(
                    controller: state.dosageForm,
                    focusNode: state.dosageFormFocus,
                    hasError: err('dosageForm'),
                  ),
                  7 => _textCell(
                    controller: state.baseUnit,
                    focusNode: state.baseUnitFocus,
                    hasError: err('baseUnit'),
                  ),
                  8 => _dropdownCell<ControlledStatus>(
                    value: state.status,
                    focusNode: state.statusFocus,
                    hasError: false,
                    items: [
                      for (final s in ControlledStatus.values)
                        DropdownMenuItem(
                          value: s,
                          child: Text(loc.t(s.localizationKey)),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => state.status = v);
                        _invalidatePlan();
                      }
                    },
                  ),
                  9 => _textCell(
                    controller: state.reorderLevel,
                    focusNode: state.reorderLevelFocus,
                    hasError: err('reorderLevel'),
                  ),
                  10 => _textCell(
                    controller: state.barcode,
                    focusNode: state.barcodeFocus,
                    hasError: false,
                  ),
                  11 => _textCell(
                    controller: state.notes,
                    focusNode: state.notesFocus,
                    hasError: false,
                  ),
                  _ => _actionsCell(
                    loc: loc,
                    onDuplicate: () => _duplicateMedicineRow(row),
                    onRemove: () => _removeMedicineRow(row),
                  ),
                };
              },
              rowFooterBuilder: (context, row) {
                final rowPlan = _medicinePlanByRow[row];
                final resolution = _medicineResolutionIssues[row];
                final issues = rowPlan == null
                    ? const <BulkIssue>[]
                    : _visibleIssues(
                        rowPlan.issues,
                        'category',
                        resolution != null,
                      );
                if (resolution == null && issues.isEmpty) return null;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (resolution != null)
                      Text(
                        _resolutionText(loc, resolution),
                        style: TextStyle(color: AppColors.error, fontSize: 12),
                      ),
                    if (issues.isNotEmpty) _issuesFooter(loc, issues),
                  ],
                );
              },
            ),
    );
  }

  // ---------------------------------------------------------------------
  // Tab B grid: Inventory Batches
  // ---------------------------------------------------------------------

  Widget _batchesGrid(AppLocalizations loc) {
    return _gridCard(
      loc: loc,
      icon: Icons.inventory_2_outlined,
      title: loc.t('bulkSectionBatches'),
      count: _batchRows.length,
      onAdd: _addBatchRow,
      onAddMany: _addManyBatchRows,
      addManyKey: const ValueKey('bulk-add-many-batches'),
      child: _batchRows.isEmpty
          ? Text(loc.t('bulkNoRows'))
          : SpreadsheetGrid(
              columns: [
                SpreadsheetColumn(
                  title: loc.t('bulkMedicine'),
                  width: _colW(240, 170),
                ),
                SpreadsheetColumn(
                  title: loc.t('batchNumber'),
                  width: _colW(140, 120),
                ),
                SpreadsheetColumn(
                  title: loc.t('quantity'),
                  width: _colW(110, 90),
                ),
                SpreadsheetColumn(
                  title: loc.t('bulkTotalPurchaseCost'),
                  width: _colW(150, 130),
                ),
                SpreadsheetColumn(
                  title: loc.t('bulkUnitPurchaseCost'),
                  width: _colW(180, 150),
                ),
                SpreadsheetColumn(
                  title: loc.t('bulkExpiryDate'),
                  width: _colW(210, 190),
                ),
                SpreadsheetColumn(
                  title: loc.t('bulkValidationStatus'),
                  width: _colW(140, 130),
                ),
                SpreadsheetColumn(title: loc.t('bulkActions'), width: 96),
              ],
              rowCount: _batchRows.length,
              focusNodes: _focusGridFor(_GridKind.batches),
              onEnterOnLastRow: (col) =>
                  _enterOnLastRow(_GridKind.batches, col),
              onPaste: (row, col, text) =>
                  _distributePaste(_GridKind.batches, row, col, text),
              cellBuilder: (context, row, column) {
                final state = _batchRows[row];
                final rowPlan = _batchPlanByRow[row];
                final errors = rowPlan == null
                    ? const <String>{}
                    : _errorFields(rowPlan.issues);
                bool err(String field) => errors.contains(field);
                return switch (column) {
                  0 => _textCell(
                    controller: state.medicine,
                    focusNode: state.medicineFocus,
                    hasError: err('medicine'),
                  ),
                  1 => _textCell(
                    controller: state.batchNumber,
                    focusNode: state.batchNumberFocus,
                    hasError: err('batchNumber'),
                  ),
                  2 => _textCell(
                    controller: state.quantity,
                    focusNode: state.quantityFocus,
                    hasError: err('quantity'),
                  ),
                  3 => _textCell(
                    controller: state.totalPurchaseCost,
                    focusNode: state.totalPurchaseCostFocus,
                    hasError: err('totalPurchaseCost'),
                  ),
                  4 => _unitCostCell(state),
                  5 => _expiryCell(state, err('expiryDate')),
                  6 => Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                    child: rowPlan == null
                        ? const SizedBox.shrink()
                        : Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: _statusChip(loc, rowPlan.status),
                          ),
                  ),
                  _ => _actionsCell(
                    loc: loc,
                    onDuplicate: () => _duplicateBatchRow(row),
                    onRemove: () => _removeBatchRow(row),
                  ),
                };
              },
              rowFooterBuilder: (context, row) {
                final rowPlan = _batchPlanByRow[row];
                final resolution = _batchResolutionIssues[row];
                final issues = rowPlan == null
                    ? const <BulkIssue>[]
                    : _visibleIssues(
                        rowPlan.issues,
                        'medicine',
                        resolution != null,
                      );
                if (resolution == null && issues.isEmpty) return null;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (resolution != null)
                      Text(
                        _resolutionText(loc, resolution),
                        style: TextStyle(color: AppColors.error, fontSize: 12),
                      ),
                    if (issues.isNotEmpty) _issuesFooter(loc, issues),
                  ],
                );
              },
            ),
    );
  }

  /// The read-only calculated unit purchase cost: derived live
  /// from the row's quantity and TOTAL cost texts with the exact
  /// service conversion; an em dash while the pair is not a valid
  /// cost basis.
  Widget _unitCostCell(_BatchRowState row) {
    final unit = tryUnitPurchasePriceStorage(
      row.quantity.text,
      row.totalPurchaseCost.text,
    );
    return Container(
      color: AppColors.background,
      alignment: AlignmentDirectional.centerStart,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 11),
      child: Text(
        unit == null
            ? '—'
            : AppFormatters.currency(ScaledValueConverter.storageToMoney(unit)),
        style: const TextStyle(color: AppColors.textPrimary),
      ),
    );
  }

  Widget _expiryCell(_BatchRowState row, bool hasError) {
    final field = TextField(
      controller: row.expiryDate,
      focusNode: row.expiryDateFocus,
      decoration: const InputDecoration(
        isDense: true,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 11),
      ),
      onChanged: (_) => _invalidatePlan(),
    );
    return Container(
      decoration: BoxDecoration(color: hasError ? _errorTint : null),
      // Phone card: labelled picker button under the field, never
      // an unlabelled calendar icon squeezing the input.
      child: _phone
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                field,
                TextButton.icon(
                  icon: const Icon(Icons.calendar_month_outlined, size: 18),
                  label: Text(
                    AppLocalizations.of(context).t('bulkPickExpiryDate'),
                  ),
                  onPressed: () => _pickExpiry(row),
                ),
              ],
            )
          : Row(
              children: [
                Expanded(child: field),
                IconButton(
                  icon: const Icon(Icons.calendar_month_outlined, size: 20),
                  tooltip: AppLocalizations.of(context).t('bulkPickExpiryDate'),
                  onPressed: () => _pickExpiry(row),
                ),
              ],
            ),
    );
  }

  Future<void> _pickExpiry(_BatchRowState row) async {
    final current = DateTime.tryParse(row.expiryDate.text.trim());
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      row.expiryDate.text = dateToExpiryString(picked);
    });
    _invalidatePlan();
  }

  // ---------------------------------------------------------------------
  // Preview + actions + build
  // ---------------------------------------------------------------------

  Widget _previewPanel(AppLocalizations loc, BulkEntryPlan plan) {
    final pricedBatches = plan.batches.where((b) => b.data != null).toList();
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              loc.t('bulkPreviewTitle'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            _countLine(loc.t('bulkTotalMedicines'), plan.medicines.length),
            _countLine(loc.t('bulkValidMedicines'), plan.readyMedicines),
            _countLine(loc.t('bulkInvalidMedicines'), plan.invalidMedicines),
            _countLine(loc.t('bulkNewCategories'), plan.categoriesToCreate),
            _countLine(loc.t('bulkMatchedCategories'), plan.matchedCategories),
            _countLine(
              loc.t('bulkDuplicateMedicines'),
              plan.duplicateMedicines + plan.potentialMedicines,
            ),
            _countLine(loc.t('bulkTotalBatches'), plan.batches.length),
            _countLine(loc.t('bulkValidBatches'), plan.readyBatches),
            _countLine(loc.t('bulkInvalidBatches'), plan.invalidBatches),
            if (_skippedEmptyRows > 0)
              _countLine(loc.t('bulkEmptyRowsSkipped'), _skippedEmptyRows),
            if (pricedBatches.isNotEmpty) ...[
              const Divider(height: 24),
              Text(
                loc.t('bulkSectionBatches'),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              for (final batch in pricedBatches) ...[
                Text(
                  '${loc.t('bulkBatchRow')} ${batch.rowIndex + 1}'
                  ' — ${batch.data!.batchNumber}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                _textLine(
                  loc.t('bulkTotalPurchaseCost'),
                  AppFormatters.currency(batch.data!.totalPurchaseCost),
                ),
                _textLine(
                  loc.t('bulkUnitPurchaseCost'),
                  AppFormatters.currency(
                    ScaledValueConverter.storageToMoney(
                      batch.data!.unitPurchasePriceStorage,
                    ),
                  ),
                ),
              ],
            ],
            if (plan.pricePreviews.isNotEmpty) ...[
              const Divider(height: 24),
              Text(
                loc.t('bulkPricePreviewTitle'),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              for (final preview in plan.pricePreviews)
                _pricePreviewBlock(loc, preview),
            ],
          ],
        ),
      ),
    );
  }

  /// One medicine's Automatic Selling Price preview: the four
  /// computed values, the preserved-manual note for override
  /// medicines, or the awaiting status when there is no cost basis.
  Widget _pricePreviewBlock(AppLocalizations loc, BulkPricePreview preview) {
    final computation = preview.computation;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            preview.medicineName,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          if (preview.isOverride)
            Text(loc.t('bulkPriceManualPreserved'))
          else if (computation == null)
            Text(
              loc.t('awaitingPriceStock'),
              style: TextStyle(color: AppColors.warning),
            )
          else ...[
            _textLine(
              loc.t('bulkPriceTotalQuantity'),
              AppFormatters.quantity(
                ScaledValueConverter.storageToQuantity(
                  computation.totalQuantityStorage,
                ),
              ),
            ),
            _textLine(
              loc.t('bulkPriceWeightedAverageCost'),
              AppFormatters.currency(
                ScaledValueConverter.storageToMoney(
                  computation.weightedAverageCostStorage,
                ),
              ),
            ),
            _textLine(
              loc.t('bulkPriceMarkup'),
              '${PricingService.formatMarkupPercent(computation.markupPercentX100)}%',
            ),
            _textLine(
              loc.t('bulkPriceCalculatedPrice'),
              AppFormatters.currency(
                ScaledValueConverter.storageToMoney(
                  computation.sellingPriceStorage,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final plan = _plan;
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
                    Icons.playlist_add,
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
                        loc.t('bulkEntry'),
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        loc.t('bulkEntrySubtitle'),
                        maxLines: 3,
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
            const SizedBox(height: 8),
            TabBar(
              controller: _tabController,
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
                Tab(text: loc.t('bulkTabMasterData')),
                Tab(text: loc.t('bulkSectionBatches')),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  ListView(
                    padding: const EdgeInsets.only(top: 12),
                    children: [
                      _categoriesGrid(loc),
                      _medicinesGrid(loc),
                      _pasteHint(loc),
                    ],
                  ),
                  ListView(
                    padding: const EdgeInsets.only(top: 12),
                    children: [_batchesGrid(loc), _pasteHint(loc)],
                  ),
                ],
              ),
            ),
            if (plan != null)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: _phone ? 340 : 260),
                child: SingleChildScrollView(child: _previewPanel(loc, plan)),
              ),
            const SizedBox(height: 12),
            if (_batchesBlocked) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.lock_outline,
                    size: 18,
                    color: AppColors.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      loc.t('bulkBatchesAdminOnly'),
                      style: const TextStyle(color: AppColors.error),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            if (_phone)
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.fact_check_outlined),
                    label: Text(
                      loc.t(_busy ? 'bulkValidating' : 'bulkValidate'),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.primary,
                      side: const BorderSide(color: AppColors.primary),
                    ),
                    onPressed: _busy ? null : _validate,
                  ),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.save_outlined),
                    label: Text(loc.t('bulkConfirmSave')),
                    onPressed:
                        (_busy ||
                            plan == null ||
                            plan.committableCount == 0 ||
                            _batchesBlocked)
                        ? null
                        : _commit,
                  ),
                ],
              )
            else
              Row(
                children: [
                  OutlinedButton.icon(
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.fact_check_outlined),
                    label: Text(
                      loc.t(_busy ? 'bulkValidating' : 'bulkValidate'),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.primary,
                      side: const BorderSide(color: AppColors.primary),
                    ),
                    onPressed: _busy ? null : _validate,
                  ),
                  const Spacer(),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.save_outlined),
                    label: Text(loc.t('bulkConfirmSave')),
                    onPressed:
                        (_busy ||
                            plan == null ||
                            plan.committableCount == 0 ||
                            _batchesBlocked)
                        ? null
                        : _commit,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _pasteHint(AppLocalizations loc) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.content_paste_outlined,
            size: 16,
            color: AppColors.textMuted,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              loc.t('bulkPasteHint'),
              style: TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
