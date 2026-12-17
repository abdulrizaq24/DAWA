import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app/theme.dart';

/// Dashboard C-5.1 grouped dual-bar chart (Sales Overview): one pair
/// of bars per bucket — current period in strong green, previous
/// period in light green — over horizontal gridlines with compact
/// Y-axis labels and bucket labels below. Tapping or hovering a
/// bucket selects it and shows a tooltip box above the chart area.
///
/// Pure presentation: the page supplies the aggregated values; this
/// widget issues no queries and holds no business data.
class GroupedBarChart extends StatelessWidget {
  final List<double> currentValues;
  final List<double> previousValues;
  final List<String> labels;

  /// Legend names used in the selection tooltip.
  final String currentLabel;
  final String previousLabel;

  /// Formats a bucket value for the tooltip (currency in the page).
  final String Function(double value) formatValue;

  final int? selectedIndex;
  final ValueChanged<int?> onSelect;

  /// Bar colours. Added for Reports C-5.9 (Purchase vs Sales renders
  /// the second series in info blue); the defaults are the dashboard's
  /// established greens, so existing callers render unchanged.
  final Color currentColor;
  final Color previousColor;

  const GroupedBarChart({
    super.key,
    required this.currentValues,
    required this.previousValues,
    required this.labels,
    required this.currentLabel,
    required this.previousLabel,
    required this.formatValue,
    required this.selectedIndex,
    required this.onSelect,
    this.currentColor = AppColors.chartGreen,
    this.previousColor = AppColors.chartGreenLight,
  });

  static const double _axisWidth = 38;
  static const double _chartHeight = 190;

  String _tooltipText(int index) {
    final label = index < labels.length ? labels[index] : '';
    final current = index < currentValues.length ? currentValues[index] : 0.0;
    final previous = index < previousValues.length
        ? previousValues[index]
        : 0.0;
    final head = label.isEmpty ? '' : '$label: ';
    return '$head$currentLabel: ${formatValue(current)} · '
        '$previousLabel: ${formatValue(previous)}';
  }

  @override
  Widget build(BuildContext context) {
    final count = math.max(currentValues.length, previousValues.length);
    if (count == 0) return const SizedBox.shrink();
    final selected = selectedIndex;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Tooltip slot: fixed height so selecting a bucket never
        // shifts the chart.
        SizedBox(
          height: 48,
          child: selected == null || selected >= count
              ? null
              : Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.textPrimary,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _tooltipText(selected),
                      maxLines: 2,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
        ),
        SizedBox(
          height: _chartHeight,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final slotWidth = (constraints.maxWidth - _axisWidth) / count;
              return Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _GroupedBarsPainter(
                        currentValues: currentValues,
                        previousValues: previousValues,
                        axisWidth: _axisWidth,
                        selectedIndex: selected,
                        currentColor: currentColor,
                        previousColor: previousColor,
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: Row(
                      children: [
                        const SizedBox(width: _axisWidth),
                        for (var i = 0; i < count; i++)
                          SizedBox(
                            width: slotWidth,
                            child: MouseRegion(
                              onEnter: (_) => onSelect(i),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => onSelect(i),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        // Visibility rule: EVERY bucket label is shown in full —
        // never abbreviated, thinned out, or truncated. When a
        // label is wider than its bucket slot (weekly ranges on a
        // phone, a year of monthly labels), labels stagger over
        // multiple rows so each gets the horizontal room it needs
        // without overlapping its neighbours. Callers that
        // pre-thin (the dashboard's 30-day mode leaves most labels
        // empty) keep their spacing: the stagger step is derived
        // from the non-empty label density. Wide layouts render
        // one row, exactly as before.
        LayoutBuilder(
          builder: (context, constraints) {
            final plotWidth = constraints.maxWidth - _axisWidth;
            final slotWidth = plotWidth / count;
            final fontSize = slotWidth < 72 ? 10.0 : 11.0;
            final nonEmpty = labels.where((l) => l.isNotEmpty).length;
            final longest = labels.fold<int>(
              0,
              (m, l) => l.length > m ? l.length : m,
            );
            // Estimated rendered width of the longest label.
            final needed = longest * fontSize * 0.62 + 6;
            final perLabel = nonEmpty == 0 ? slotWidth : plotWidth / nonEmpty;
            final rows = perLabel >= needed
                ? 1
                : (needed / perLabel).ceil().clamp(1, 4);
            final labelWidth = needed.clamp(slotWidth, constraints.maxWidth);
            return SizedBox(
              height: rows * 15.0,
              child: Stack(
                children: [
                  for (var i = 0; i < count && i < labels.length; i++)
                    if (labels[i].isNotEmpty)
                      Positioned(
                        left:
                            (_axisWidth +
                                    i * slotWidth +
                                    slotWidth / 2 -
                                    labelWidth / 2)
                                .clamp(0.0, constraints.maxWidth - labelWidth),
                        top: (i % rows) * 15.0,
                        width: labelWidth,
                        child: Text(
                          labels[i],
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: fontSize,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

class _GroupedBarsPainter extends CustomPainter {
  final List<double> currentValues;
  final List<double> previousValues;
  final double axisWidth;
  final int? selectedIndex;
  final Color currentColor;
  final Color previousColor;

  const _GroupedBarsPainter({
    required this.currentValues,
    required this.previousValues,
    required this.axisWidth,
    required this.selectedIndex,
    this.currentColor = AppColors.chartGreen,
    this.previousColor = AppColors.chartGreenLight,
  });

  static String _compact(double value) {
    if (value >= 1000) {
      final k = value / 1000;
      return '${k.toStringAsFixed(k >= 100 ? 0 : 1)}k';
    }
    return value.toStringAsFixed(0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final count = math.max(currentValues.length, previousValues.length);
    if (count == 0) return;
    var maxValue = 0.0;
    for (final v in currentValues) {
      maxValue = math.max(maxValue, v);
    }
    for (final v in previousValues) {
      maxValue = math.max(maxValue, v);
    }
    if (maxValue <= 0) maxValue = 1;

    final plotWidth = size.width - axisWidth;
    final slotWidth = plotWidth / count;
    const gridSteps = 4;

    final gridPaint = Paint()
      ..color = AppColors.border
      ..strokeWidth = 1;
    final labelStyle = const TextStyle(
      color: AppColors.textMuted,
      fontSize: 10,
    );
    for (var step = 0; step <= gridSteps; step++) {
      final fraction = step / gridSteps;
      final y = size.height - fraction * size.height;
      canvas.drawLine(Offset(axisWidth, y), Offset(size.width, y), gridPaint);
      final painter = TextPainter(
        text: TextSpan(text: _compact(maxValue * fraction), style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: axisWidth - 6);
      painter.paint(
        canvas,
        Offset(axisWidth - 6 - painter.width, y - painter.height / 2),
      );
    }

    Paint makePaint(Color color) => Paint()..color = color;
    final highlightPaint = Paint()
      ..color = AppColors.background
      ..style = PaintingStyle.fill;

    for (var i = 0; i < count; i++) {
      final slotX = axisWidth + i * slotWidth;
      if (selectedIndex == i) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(slotX + 1, 0, slotWidth - 2, size.height),
            const Radius.circular(6),
          ),
          highlightPaint,
        );
      }
      final groupWidth = slotWidth * 0.62;
      final barWidth = (groupWidth - 4) / 2;
      final groupX = slotX + (slotWidth - groupWidth) / 2;
      void drawBar(double value, double x, Paint paint) {
        if (value <= 0) return;
        final h = (value / maxValue) * (size.height - 4);
        final rect = RRect.fromRectAndCorners(
          Rect.fromLTWH(x, size.height - h, barWidth, h),
          topLeft: const Radius.circular(4),
          topRight: const Radius.circular(4),
        );
        canvas.drawRRect(rect, paint);
      }

      drawBar(
        i < currentValues.length ? currentValues[i] : 0,
        groupX,
        makePaint(currentColor),
      );
      drawBar(
        i < previousValues.length ? previousValues[i] : 0,
        groupX + barWidth + 4,
        makePaint(previousColor),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _GroupedBarsPainter oldDelegate) {
    return oldDelegate.currentValues != currentValues ||
        oldDelegate.previousValues != previousValues ||
        oldDelegate.selectedIndex != selectedIndex ||
        oldDelegate.currentColor != currentColor ||
        oldDelegate.previousColor != previousColor;
  }
}
