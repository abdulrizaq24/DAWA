import 'dart:math' as math;

import 'package:flutter/material.dart';

/// One doughnut segment (Dashboard C-5.1, Payment Methods).
class DoughnutSegment {
  final double value;
  final Color color;

  const DoughnutSegment({required this.value, required this.color});
}

/// Dashboard C-5.1 doughnut chart: flat arc segments with a small
/// gap between them, drawn with [CustomPaint]. Pure presentation —
/// the page supplies real payment totals and renders the centre
/// label and legend.
class DoughnutChart extends StatelessWidget {
  final List<DoughnutSegment> segments;
  final double size;
  final double strokeWidth;

  const DoughnutChart({
    super.key,
    required this.segments,
    this.size = 168,
    this.strokeWidth = 26,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _DoughnutPainter(segments: segments, strokeWidth: strokeWidth),
      ),
    );
  }
}

class _DoughnutPainter extends CustomPainter {
  final List<DoughnutSegment> segments;
  final double strokeWidth;

  const _DoughnutPainter({required this.segments, required this.strokeWidth});

  @override
  void paint(Canvas canvas, Size size) {
    final total = segments.fold<double>(0, (sum, s) => sum + s.value);
    if (total <= 0) return;
    final rect = Offset.zero & size;
    final arcRect = rect.deflate(strokeWidth / 2 + 1);
    const gap = 0.045; // radians between segments
    var start = -math.pi / 2;
    final drawable = segments.where((s) => s.value > 0).toList();
    for (final segment in drawable) {
      final sweep = (segment.value / total) * math.pi * 2;
      final paint = Paint()
        ..color = segment.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt;
      final effectiveGap = drawable.length > 1 ? gap : 0.0;
      canvas.drawArc(
        arcRect,
        start + effectiveGap / 2,
        math.max(0.0, sweep - effectiveGap),
        false,
        paint,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DoughnutPainter oldDelegate) {
    return oldDelegate.segments != segments ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}
