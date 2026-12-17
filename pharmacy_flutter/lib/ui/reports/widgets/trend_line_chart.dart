import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app/theme.dart';

/// One point of the Reports trend (C-5.9): a bucket label with the
/// bucket's net-sales revenue and gross profit, both computed by the
/// page from `ReportDao.getFinancialSummary` — this widget is a pure
/// function of its data and issues no queries.
class TrendLinePoint {
  final String label;
  final double revenue;
  final double profit;

  const TrendLinePoint({
    required this.label,
    required this.revenue,
    required this.profit,
  });
}

/// Reports C-5.9 Sales & Profit Trend line chart: two series
/// (revenue in strong emerald, gross profit in lighter green) with
/// data-point dots, a soft fill under the revenue line, horizontal
/// gridlines with compact Y-axis labels, and bucket labels below —
/// drawn with [CustomPaint] in the same visual language as the
/// dashboard's grouped-bar chart.
class TrendLineChart extends StatelessWidget {
  final List<TrendLinePoint> points;

  const TrendLineChart({super.key, required this.points});

  static const double _axisWidth = 38;
  static const double _chartHeight = 190;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: _chartHeight,
          child: CustomPaint(
            painter: _TrendLinePainter(points: points, axisWidth: _axisWidth),
          ),
        ),
        const SizedBox(height: 6),
        // Visibility rule: EVERY bucket label is shown in full —
        // never abbreviated, thinned out, or truncated. When a
        // label is wider than its bucket slot (weekly ranges on a
        // phone, a year of monthly labels), labels stagger over
        // multiple rows so each gets the horizontal room it needs
        // without overlapping its neighbours. Wide layouts render
        // one row, exactly as before.
        LayoutBuilder(
          builder: (context, constraints) {
            final plotWidth = constraints.maxWidth - _axisWidth;
            final slotWidth = plotWidth / points.length;
            final fontSize = slotWidth < 72 ? 10.0 : 11.0;
            final longest = points.fold<int>(
              0,
              (m, p) => p.label.length > m ? p.label.length : m,
            );
            final needed = longest * fontSize * 0.62 + 6;
            final rows = slotWidth >= needed
                ? 1
                : (needed / slotWidth).ceil().clamp(1, 4);
            final labelWidth = needed.clamp(slotWidth, constraints.maxWidth);
            return SizedBox(
              height: rows * 15.0,
              child: Stack(
                children: [
                  for (var i = 0; i < points.length; i++)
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
                        points[i].label,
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

class _TrendLinePainter extends CustomPainter {
  final List<TrendLinePoint> points;
  final double axisWidth;

  const _TrendLinePainter({required this.points, required this.axisWidth});

  static String _compact(double value) {
    if (value >= 1000) {
      final k = value / 1000;
      return '${k.toStringAsFixed(k >= 100 ? 0 : 1)}k';
    }
    return value.toStringAsFixed(0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    var maxValue = 0.0;
    for (final p in points) {
      maxValue = math.max(maxValue, math.max(p.revenue, p.profit));
    }
    if (maxValue <= 0) maxValue = 1;

    final plotWidth = size.width - axisWidth;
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

    Offset pointAt(int index, double value) {
      final x = points.length == 1
          ? axisWidth + plotWidth / 2
          : axisWidth + index * plotWidth / (points.length - 1);
      final y = size.height - (value / maxValue) * (size.height - 8);
      return Offset(x, y);
    }

    void drawSeries(double Function(TrendLinePoint) value, Color color) {
      final path = Path();
      for (var i = 0; i < points.length; i++) {
        final pt = pointAt(i, value(points[i]));
        if (i == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      final linePaint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round;
      canvas.drawPath(path, linePaint);
      final dotFill = Paint()..color = color;
      final dotRing = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      for (var i = 0; i < points.length; i++) {
        final pt = pointAt(i, value(points[i]));
        canvas.drawCircle(pt, 3, dotFill);
        canvas.drawCircle(pt, 3, dotRing);
      }
    }

    // Soft area fill under the revenue line (drawn first, beneath
    // both series).
    if (points.length > 1) {
      final area = Path();
      for (var i = 0; i < points.length; i++) {
        final pt = pointAt(i, points[i].revenue);
        if (i == 0) {
          area.moveTo(pt.dx, pt.dy);
        } else {
          area.lineTo(pt.dx, pt.dy);
        }
      }
      final last = pointAt(points.length - 1, 0);
      final first = pointAt(0, 0);
      area
        ..lineTo(last.dx, size.height)
        ..lineTo(first.dx, size.height)
        ..close();
      canvas.drawPath(
        area,
        Paint()..color = AppColors.primary.withValues(alpha: 0.07),
      );
    }

    drawSeries((p) => p.revenue, AppColors.primary);
    drawSeries((p) => p.profit, AppColors.chartGreen);
  }

  @override
  bool shouldRepaint(covariant _TrendLinePainter oldDelegate) {
    return oldDelegate.points != points || oldDelegate.axisWidth != axisWidth;
  }
}
