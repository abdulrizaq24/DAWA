import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme.dart';

/// Minimal hand-rolled bar chart (C-5.0). No chart package is used:
/// bars are painted with [CustomPaint] from values the caller has
/// already loaded for the screen — this widget performs no queries
/// and holds no state.
///
/// [values] are drawn left-to-right in order; [labels] (optional) are
/// rendered under each bar. Bars use the primary emerald, with the
/// final bar in deep emerald to anchor "most recent".
class MiniBarChart extends StatelessWidget {
  final List<double> values;
  final List<String>? labels;
  final double height;

  const MiniBarChart({
    super.key,
    required this.values,
    this.labels,
    this.height = 96,
  });

  @override
  Widget build(BuildContext context) {
    if (values.isEmpty) return const SizedBox.shrink();
    final maxValue = values.reduce((a, b) => a > b ? a : b);
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _MiniBarChartPainter(
          values: values,
          labels: labels,
          maxValue: maxValue,
          textDirection: Directionality.of(context),
          labelStyle: const TextStyle(
            color: AppColors.textSecondary,
            fontSize: 10,
          ),
          textScaler: MediaQuery.textScalerOf(context),
        ),
        size: Size.infinite,
      ),
    );
  }
}

class _MiniBarChartPainter extends CustomPainter {
  final List<double> values;
  final List<String>? labels;
  final double maxValue;
  final TextDirection textDirection;
  final TextStyle labelStyle;
  final TextScaler textScaler;

  _MiniBarChartPainter({
    required this.values,
    required this.labels,
    required this.maxValue,
    required this.textDirection,
    required this.labelStyle,
    required this.textScaler,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final count = values.length;
    final slotWidth = size.width / count;
    // Narrow slots (phone width, many bars): labels rotate
    // diagonally so EVERY label stays visible — never thinned out
    // or hidden. The taller label band comes out of the chart
    // height; wide slots keep the original horizontal labels.
    final rotateLabels = labels != null && slotWidth < 36;
    final labelHeight = labels == null ? 0.0 : (rotateLabels ? 38.0 : 16.0);
    final chartHeight = size.height - labelHeight;
    final barWidth = (slotWidth * 0.55).clamp(4.0, 36.0);
    final radius = Radius.circular(barWidth / 4 > 4 ? 4 : barWidth / 4);

    final basePaint = Paint()..color = AppColors.border;
    canvas.drawLine(
      Offset(0, chartHeight - 0.5),
      Offset(size.width, chartHeight - 0.5),
      basePaint,
    );

    for (var i = 0; i < count; i++) {
      // In RTL the first (oldest) value sits at the right, matching
      // the reading direction of the surrounding layout.
      final slotIndex = textDirection == TextDirection.rtl ? count - 1 - i : i;
      final centerX = slotWidth * slotIndex + slotWidth / 2;
      final fraction = maxValue > 0 ? values[i] / maxValue : 0.0;
      // A non-zero value always shows at least a sliver of bar.
      final barHeight = fraction == 0
          ? 0.0
          : (fraction * (chartHeight - 4)).clamp(3.0, chartHeight - 4);
      final rect = RRect.fromRectAndCorners(
        Rect.fromLTWH(
          centerX - barWidth / 2,
          chartHeight - barHeight,
          barWidth,
          barHeight,
        ),
        topLeft: radius,
        topRight: radius,
      );
      final paint = Paint()
        ..color = i == count - 1 ? AppColors.deepEmerald : AppColors.primary;
      if (barHeight > 0) canvas.drawRRect(rect, paint);

      if (labels != null && i < labels!.length) {
        final textPainter = TextPainter(
          text: TextSpan(text: labels![i], style: labelStyle),
          textDirection: textDirection,
          textScaler: textScaler,
          maxLines: 1,
        )..layout();
        if (rotateLabels) {
          canvas.save();
          canvas.translate(centerX, chartHeight + 4);
          canvas.rotate(
            textDirection == TextDirection.rtl ? math.pi / 4 : -math.pi / 4,
          );
          // Anchor the label's end at the bar so the diagonal text
          // runs down-away from its bar without crossing neighbours.
          final dx = textDirection == TextDirection.rtl
              ? 0.0
              : -textPainter.width;
          textPainter.paint(canvas, Offset(dx, 0));
          canvas.restore();
        } else {
          final labelX = (centerX - textPainter.width / 2)
              .clamp(0.0, math.max(0.0, size.width - textPainter.width))
              .toDouble();
          textPainter.paint(canvas, Offset(labelX, chartHeight + 3));
        }
      }
    }
  }

  @override
  bool shouldRepaint(_MiniBarChartPainter oldDelegate) {
    return oldDelegate.values != values ||
        oldDelegate.labels != labels ||
        oldDelegate.maxValue != maxValue ||
        oldDelegate.textDirection != textDirection;
  }
}
