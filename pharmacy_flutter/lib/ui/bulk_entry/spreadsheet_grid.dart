import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../shared/responsive.dart';

/// One column of a [SpreadsheetGrid]: a localized header [title] and
/// a fixed content [width]. The row-number gutter and the row
/// actions are not columns — the gutter is built in, and actions are
/// conventionally the last column with a null focus node.
class SpreadsheetColumn {
  final String title;
  final double width;

  const SpreadsheetColumn({required this.title, required this.width});
}

/// Builds the editor/display widget for one grid cell.
typedef SpreadsheetCellBuilder =
    Widget Function(BuildContext context, int row, int column);

/// Builds an optional full-width footer under a data row (used for
/// the row's validation issue lines). Null hides the footer.
typedef SpreadsheetRowFooterBuilder =
    Widget? Function(BuildContext context, int row);

/// An Excel-like editable grid built purely from Flutter primitives.
///
/// Layout: a header row and one row per record, with a row-number
/// gutter on the start side. Header and rows live inside ONE
/// horizontal [SingleChildScrollView], so they always scroll
/// together; vertical scrolling is the host's responsibility (the
/// grid sizes itself to its content height).
///
/// Keyboard model (spreadsheet conventions):
/// * Tab / Shift+Tab move cell to cell in row-major order across
///   every focusable cell, dropdowns included.
/// * Enter moves to the same column of the next row; on the last
///   row it asks the host to append a row ([onEnterOnLastRow]) and
///   the host focuses the new cell.
/// * ArrowUp / ArrowDown move within the column.
/// * Ctrl+V (or Cmd+V) reads the clipboard and hands the text to
///   [onPaste] together with the focused cell; the host distributes
///   TSV content into cells.
///
/// Enter/arrows are NOT intercepted for columns listed in
/// [editorOwnedKeyColumns] (dropdown cells own those keys: Enter
/// opens the menu, arrows are the dropdown's own shortcuts). Key
/// handling sits in a [Focus] ancestor of every cell, so it runs
/// before the app-level text-editing shortcuts — a handled key
/// never reaches them.
///
/// Focus nodes are owned by the host's row holders (one per
/// focusable cell) and passed in as [focusNodes] — `[row][column]`,
/// null for read-only/display/actions cells. The grid never creates
/// or disposes them.
class SpreadsheetGrid extends StatefulWidget {
  final List<SpreadsheetColumn> columns;
  final int rowCount;
  final List<List<FocusNode?>> focusNodes;
  final Set<int> editorOwnedKeyColumns;
  final SpreadsheetCellBuilder cellBuilder;
  final SpreadsheetRowFooterBuilder? rowFooterBuilder;
  final void Function(int column)? onEnterOnLastRow;
  final void Function(int row, int column, String text)? onPaste;

  const SpreadsheetGrid({
    super.key,
    required this.columns,
    required this.rowCount,
    required this.focusNodes,
    this.editorOwnedKeyColumns = const {},
    required this.cellBuilder,
    this.rowFooterBuilder,
    this.onEnterOnLastRow,
    this.onPaste,
  });

  @override
  State<SpreadsheetGrid> createState() => _SpreadsheetGridState();
}

class _SpreadsheetGridState extends State<SpreadsheetGrid> {
  static const double _gutterWidth = 44;

  /// The grid's own key-handler node: never focusable itself, it
  /// only sits in the focus chain above every cell.
  final FocusNode _keyScopeNode = FocusNode(debugLabel: 'SpreadsheetGrid');

  /// Drives the always-visible horizontal scrollbar shown when the
  /// grid is wider than its viewport (phone widths especially):
  /// without it there was no hint the columns continue off-screen.
  final ScrollController _horizontalController = ScrollController();

  @override
  void initState() {
    super.initState();
    _keyScopeNode.onKeyEvent = _onKeyEvent;
  }

  @override
  void dispose() {
    _keyScopeNode.dispose();
    _horizontalController.dispose();
    super.dispose();
  }

  double get _totalWidth =>
      _gutterWidth + widget.columns.fold<double>(0, (sum, c) => sum + c.width);

  /// The focusable cells in row-major order.
  List<(int, int, FocusNode)> get _focusableCells {
    final cells = <(int, int, FocusNode)>[];
    for (var r = 0; r < widget.focusNodes.length; r++) {
      final row = widget.focusNodes[r];
      for (var c = 0; c < row.length; c++) {
        final node = row[c];
        if (node != null) cells.add((r, c, node));
      }
    }
    return cells;
  }

  (int, int)? get _focusedCell {
    for (final (r, c, node) in _focusableCells) {
      if (node.hasPrimaryFocus) return (r, c);
    }
    return null;
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final focused = _focusedCell;
    if (focused == null) return KeyEventResult.ignored;
    final (row, column) = focused;
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;

    if (key == LogicalKeyboardKey.keyV &&
        (keyboard.isControlPressed || keyboard.isMetaPressed)) {
      final onPaste = widget.onPaste;
      if (onPaste == null) return KeyEventResult.ignored;
      Clipboard.getData(Clipboard.kTextPlain).then((data) {
        final text = data?.text;
        if (text != null && text.isNotEmpty) onPaste(row, column, text);
      });
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.tab) {
      _step(row, column, keyboard.isShiftPressed ? -1 : 1);
      return KeyEventResult.handled;
    }

    // Dropdown cells own Enter and the arrow keys.
    if (widget.editorOwnedKeyColumns.contains(column)) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _moveDown(row, column);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveWithinColumn(row + 1, column);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveWithinColumn(row - 1, column);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Tab-order step through the focusable cells, clamped at both
  /// ends (focus stays on the first/last cell).
  void _step(int row, int column, int direction) {
    final cells = _focusableCells;
    final index = cells.indexWhere((c) => c.$1 == row && c.$2 == column);
    if (index < 0) return;
    final target = index + direction;
    if (target < 0 || target >= cells.length) return;
    cells[target].$3.requestFocus();
  }

  void _moveDown(int row, int column) {
    if (row + 1 < widget.rowCount) {
      _moveWithinColumn(row + 1, column);
    } else {
      widget.onEnterOnLastRow?.call(column);
    }
  }

  void _moveWithinColumn(int row, int column) {
    if (row < 0 || row >= widget.focusNodes.length) return;
    final nodes = widget.focusNodes[row];
    if (column < nodes.length && nodes[column] != null) {
      nodes[column]!.requestFocus();
      return;
    }
    // Defensive: land on the row's first focusable cell.
    for (final node in nodes) {
      if (node != null) {
        node.requestFocus();
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Phone widths: a multi-column spreadsheet cannot show every
    // column, so each row becomes a stacked card with every field
    // labelled and visible (same cell widgets, controllers and
    // focus nodes — only the arrangement changes).
    if (MediaQuery.sizeOf(context).width < AppBreakpoints.mobile) {
      return Focus(
        focusNode: _keyScopeNode,
        canRequestFocus: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (var r = 0; r < widget.rowCount; r++) _rowCard(r)],
        ),
      );
    }
    return Focus(
      focusNode: _keyScopeNode,
      canRequestFocus: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scrollable = _totalWidth > constraints.maxWidth;
          final grid = SingleChildScrollView(
            controller: _horizontalController,
            scrollDirection: Axis.horizontal,
            // Room for the scrollbar so it never covers the last row.
            padding: EdgeInsets.only(bottom: scrollable ? 12 : 0),
            child: SizedBox(
              width: _totalWidth,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _headerRow(),
                  for (var r = 0; r < widget.rowCount; r++) ...[
                    _dataRow(r),
                    _footer(r),
                  ],
                ],
              ),
            ),
          );
          if (!scrollable) return grid;
          return Scrollbar(
            controller: _horizontalController,
            thumbVisibility: true,
            child: grid,
          );
        },
      ),
    );
  }

  /// One spreadsheet row as a phone card: row number, then every
  /// column as a labelled field, then the row footer (issues).
  Widget _rowCard(int row) {
    final footer = widget.rowFooterBuilder?.call(context, row);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: row.isOdd ? const Color(0xFFFBFCFB) : Colors.white,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '# ${row + 1}',
            style: TextStyle(
              color: AppColors.textMuted,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          for (var c = 0; c < widget.columns.length; c++) ...[
            const SizedBox(height: 10),
            Text(
              widget.columns[c].title,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: AppColors.textMuted,
              ),
            ),
            const SizedBox(height: 4),
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.border),
                borderRadius: BorderRadius.circular(8),
              ),
              child: widget.cellBuilder(context, row, c),
            ),
          ],
          if (footer != null) ...[const SizedBox(height: 8), footer],
        ],
      ),
    );
  }

  Widget _headerRow() {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.background,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          _gutterCell(
            const Text(
              '#',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
            ),
          ),
          for (var c = 0; c < widget.columns.length; c++)
            SizedBox(
              width: widget.columns[c].width,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Text(
                  widget.columns[c].title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _dataRow(int row) {
    return Container(
      decoration: BoxDecoration(
        color: row.isOdd ? const Color(0xFFFBFCFB) : Colors.white,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _gutterCell(
            Text(
              '${row + 1}',
              style: TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
          ),
          for (var c = 0; c < widget.columns.length; c++)
            SizedBox(
              width: widget.columns[c].width,
              child: widget.cellBuilder(context, row, c),
            ),
        ],
      ),
    );
  }

  Widget _gutterCell(Widget child) {
    return Container(
      width: _gutterWidth,
      alignment: AlignmentDirectional.center,
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.background,
        border: BorderDirectional(end: BorderSide(color: AppColors.border)),
      ),
      child: child,
    );
  }

  Widget _footer(int row) {
    final builder = widget.rowFooterBuilder;
    if (builder == null) return const SizedBox.shrink();
    final content = builder(context, row);
    if (content == null) return const SizedBox.shrink();
    return Container(
      width: _totalWidth,
      padding: EdgeInsetsDirectional.only(
        start: _gutterWidth + 8,
        end: 8,
        top: 4,
        bottom: 6,
      ),
      child: content,
    );
  }
}
