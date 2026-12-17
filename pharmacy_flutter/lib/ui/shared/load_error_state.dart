import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';

/// The one shared page-level load-error presentation (Phase E4,
/// findings B-1 / A-1 / C-12 / F-2).
///
/// Every asynchronous list/section that can fail renders this widget
/// instead of a raw exception string, a spinner that never ends, or —
/// worst — plausible-looking zero values. The message is the generic
/// localized `loadError` string: snapshot/exception text is a
/// developer diagnostic and is never shown to users. [onRetry], when
/// provided, must re-execute the failed load (a stored future/stream
/// is recreated), never merely clear the error.
class LoadErrorState extends StatelessWidget {
  final VoidCallback? onRetry;

  const LoadErrorState({super.key, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: AppColors.textSecondary),
            const SizedBox(height: 12),
            Text(loc.t('loadError'), textAlign: TextAlign.center),
            if (onRetry != null) ...[
              const SizedBox(height: 12),
              ElevatedButton(onPressed: onRetry, child: Text(loc.t('retry'))),
            ],
          ],
        ),
      ),
    );
  }
}
