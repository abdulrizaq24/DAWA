import 'package:flutter/material.dart';

import '../../../app/theme.dart';

/// Dashboard C-5.1 pastel KPI card: label top-left, a small icon in a
/// white circular background at the top-right, a large value beneath
/// the label, and a fixed-height comparison slot beneath the value so
/// all four cards keep the same height whether or not a comparison
/// line is shown.
class KpiCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color background;

  /// Pre-formatted comparison line (e.g. "+2.5% from yesterday"), or
  /// null when no honest comparison exists (yesterday's base was 0
  /// and today's value is not). The slot keeps its height either way.
  final String? comparisonText;

  /// True renders the comparison in success green, false in error
  /// red. Ignored when [comparisonText] is null.
  final bool comparisonPositive;

  final VoidCallback? onTap;

  /// Visible label for the tap action (visibility rule: a tappable
  /// card must say so). Shown with an arrow icon on narrow cards
  /// when [onTap] is set; wide cards keep the established layout.
  final String? tapHintLabel;

  const KpiCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.background,
    this.comparisonText,
    this.comparisonPositive = true,
    this.onTap,
    this.tapHintLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.black.withValues(alpha: 0.04)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.05),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    width: 34,
                    height: 34,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(icon, size: 18, color: AppColors.deepEmerald),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  value,
                  style: const TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.bold,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              // Fixed-height comparison slot: the card height never
              // depends on whether a comparison could be computed.
              // On narrow (phone) cards the slot is taller and the
              // comparison wraps to two lines instead of truncating,
              // and a tappable card shows its action label.
              Builder(
                builder: (context) {
                  // MediaQuery, not LayoutBuilder: KPI rows wrap
                  // cards in IntrinsicHeight, which cannot query
                  // intrinsic dimensions through a LayoutBuilder.
                  final narrow = MediaQuery.sizeOf(context).width < 600;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        height: narrow ? 34 : 18,
                        child: comparisonText == null
                            ? null
                            : Text(
                                comparisonText!,
                                maxLines: narrow ? 2 : 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: comparisonPositive
                                      ? AppColors.success
                                      : AppColors.error,
                                ),
                              ),
                      ),
                      if (narrow && onTap != null && tapHintLabel != null) ...[
                        const SizedBox(height: 6),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                tapHintLabel!,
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
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
