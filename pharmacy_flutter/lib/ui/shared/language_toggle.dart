import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../providers/locale_provider.dart';

class LanguageToggle extends ConsumerWidget {
  final bool compact;

  const LanguageToggle({super.key, this.compact = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentLocale = ref.watch(localeProvider);
    final isEn = currentLocale.languageCode == 'en';
    final theme = Theme.of(context);
    final loc = AppLocalizations.of(context);

    if (compact) {
      return Tooltip(
        message: loc.t('language'),
        child: TextButton.icon(
          // C-5.1: the compact variant lives in the dark sidebar;
          // white foreground keeps it legible there (themed primary
          // green on forest green was not readable).
          style: TextButton.styleFrom(foregroundColor: Colors.white),
          icon: const Icon(Icons.language, size: 18),
          label: Text(
            isEn ? loc.t('english') : loc.t('arabic'),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
          ),
          onPressed: () {
            ref.read(localeProvider.notifier).toggleLocale();
          },
        ),
      );
    }

    return Tooltip(
      message: loc.t('language'),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.border),
        ),
        padding: const EdgeInsets.all(2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _LanguageOption(
              label: loc.t('english'),
              flag: '🇬🇧',
              isSelected: isEn,
              onTap: () => ref
                  .read(localeProvider.notifier)
                  .setLocale(const Locale('en')),
              theme: theme,
            ),
            const SizedBox(width: 2),
            _LanguageOption(
              label: loc.t('arabic'),
              flag: '🇸🇦',
              isSelected: !isEn,
              onTap: () => ref
                  .read(localeProvider.notifier)
                  .setLocale(const Locale('ar')),
              theme: theme,
            ),
          ],
        ),
      ),
    );
  }
}

class _LanguageOption extends StatelessWidget {
  final String label;
  final String flag;
  final bool isSelected;
  final VoidCallback onTap;
  final ThemeData theme;

  const _LanguageOption({
    required this.label,
    required this.flag,
    required this.isSelected,
    required this.onTap,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected ? theme.colorScheme.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(flag, style: const TextStyle(fontSize: 12)),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  color: isSelected ? Colors.white : AppColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
