import 'package:flutter/material.dart';

import '../../../app/theme.dart';

/// Dashboard C-5.1 white content panel: rounded corners, hairline
/// border and a subtle shadow on the neutral canvas, with an optional
/// heading row (title at the start, [trailing] at the end).
class DashboardPanel extends StatelessWidget {
  final String? title;
  final Widget? titleLeading;
  final Widget? trailing;
  final Widget child;

  const DashboardPanel({
    super.key,
    this.title,
    this.titleLeading,
    this.trailing,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            // Phone widths: title + trailing (chart legend, period
            // selector, view-all) cannot share one row without the
            // title truncating to a fragment, so below 520dp of
            // panel width the trailing drops to its own end-aligned
            // row under the full-width title. Wider panels render
            // exactly as before.
            LayoutBuilder(
              builder: (context, constraints) {
                final titleText = Text(
                  title!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: AppColors.textPrimary,
                  ),
                );
                final titleRow = Row(
                  children: [
                    if (titleLeading != null) ...[
                      ?titleLeading,
                      const SizedBox(width: 8),
                    ],
                    Expanded(child: titleText),
                  ],
                );
                if (trailing == null) return titleRow;
                if (constraints.maxWidth < 520) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      titleRow,
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: trailing,
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    if (titleLeading != null) ...[
                      ?titleLeading,
                      const SizedBox(width: 8),
                    ],
                    Expanded(child: titleText),
                    ?trailing,
                  ],
                );
              },
            ),
            const SizedBox(height: 16),
          ],
          child,
        ],
      ),
    );
  }
}
