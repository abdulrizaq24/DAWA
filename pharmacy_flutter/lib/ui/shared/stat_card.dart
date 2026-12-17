import 'package:flutter/material.dart';

import '../../app/theme.dart';

/// Shared KPI / summary card (C-5.0): a tinted icon tile, a secondary
/// caption and a prominent value, inside the standard surface card.
/// Used by the Dashboard; other modules can adopt it for their summary
/// figures so KPI presentation stays identical app-wide.
class StatCard extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;

  const StatCard({
    super.key,
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Phone-width cards (e.g. a 2-up KPI grid at 360dp) get
            // tighter padding/icon so the text column keeps a usable
            // width; roomy cards keep the original metrics exactly.
            final narrow = constraints.maxWidth < 220;
            return Padding(
              padding: EdgeInsets.all(narrow ? 14 : 20),
              child: Row(
                children: [
                  Container(
                    padding: EdgeInsets.all(narrow ? 9 : 12),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(icon, color: color, size: narrow ? 24 : 28),
                  ),
                  SizedBox(width: narrow ? 10 : 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 4),
                        // The value scales down as a whole in a narrow
                        // card or at large text scaling instead of
                        // overflowing the fixed-height card row (E8 F-12).
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            value,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onTap != null)
                    const Icon(
                      Icons.arrow_forward_ios_rounded,
                      size: 14,
                      color: AppColors.textSecondary,
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
