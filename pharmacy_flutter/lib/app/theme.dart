import 'package:flutter/material.dart';

/// Centralized design tokens for the C-5.0 visual identity.
///
/// Emerald-green / neutral-grey palette. Every screen should take its
/// colours from here (directly or via [Theme.of]) instead of hardcoding
/// hex values, so the identity stays consistent across modules.
class AppColors {
  AppColors._();

  /// Primary brand emerald.
  static const Color primary = Color(0xFF07845B);

  /// Deep emerald: pressed/active states, text on light emerald.
  static const Color deepEmerald = Color(0xFF00543B);

  /// Light emerald: selected pills, icon tiles, subtle fills.
  static const Color lightEmerald = Color(0xFFE7F4EE);

  /// Application (scaffold) background.
  static const Color background = Color(0xFFF2F3F2);

  /// Card / panel surface.
  static const Color surface = Color(0xFFFFFFFF);

  /// Primary text.
  static const Color textPrimary = Color(0xFF171C19);

  /// Secondary text (captions, hints).
  static const Color textSecondary = Color(0xFF8B918D);

  /// Readable muted text: secondary content that still needs contrast
  /// (nav labels, table secondary text). Derived from the secondary
  /// token, darkened for legibility at small sizes.
  static const Color textMuted = Color(0xFF5A615C);

  /// Hairline borders and dividers.
  static const Color border = Color(0xFFE8EBE8);

  /// Status tones.
  static const Color success = Color(0xFF16834F);
  static const Color warning = Color(0xFFD99A28);
  static const Color error = Color(0xFFD94A4A);
  static const Color info = Color(0xFF3986C8);

  /// Dashboard C-5.1 tokens (additive): dark forest-green sidebar,
  /// pastel KPI cards sampled from the C-5.1 reference, and the
  /// grouped-bar chart greens.
  static const Color sidebarBackground = Color(0xFF0A3A29);
  static const Color sidebarActive = Color(0xFF1E9E6A);
  static const Color kpiGreen = Color(0xFFDFF5C8);
  static const Color kpiYellow = Color(0xFFFFF3B0);
  static const Color kpiBlue = Color(0xFFDCEBFF);
  static const Color kpiPurple = Color(0xFFF0DFFF);
  static const Color chartGreen = Color(0xFF63A50F);
  static const Color chartGreenLight = Color(0xFFC9E7B0);

  /// POS C-5.2 tokens (additive): soft mint page background and the
  /// pastel product-tile palette (washed background + deeper icon
  /// tone) cycled across the catalog grid and the cart rows.
  static const Color posBackground = Color(0xFFEEF4EF);
  static const Color tileGreen = Color(0xFFE4F2D8);
  static const Color tileGreenIcon = Color(0xFF4C7A34);
  static const Color tileYellow = Color(0xFFFBF3C9);
  static const Color tileYellowIcon = Color(0xFF8A6D1F);
  static const Color tileBlue = Color(0xFFE1EEFB);
  static const Color tileBlueIcon = Color(0xFF2F5D8A);
  static const Color tilePurple = Color(0xFFEFE4FA);
  static const Color tilePurpleIcon = Color(0xFF6A4C93);
  static const Color tilePink = Color(0xFFFBE7EF);
  static const Color tilePinkIcon = Color(0xFFA34A6E);

  /// Status badge tints (tone colour washed out over white) and the
  /// darker warning text used on its tint for contrast.
  static const Color successContainer = Color(0xFFE6F4EC);
  static const Color warningContainer = Color(0xFFFBF2DF);
  static const Color warningText = Color(0xFFA8741A);
  static const Color errorContainer = Color(0xFFFCEAEA);
  static const Color infoContainer = Color(0xFFEAF3FA);
}

class AppTheme {
  AppTheme._();

  // Legacy constant names, retained and re-pointed at the C-5.0
  // tokens so any reference keeps compiling with the new identity.
  static const Color primaryColor = AppColors.primary;
  static const Color primaryContainer = AppColors.lightEmerald;
  static const Color secondaryColor = AppColors.deepEmerald;
  static const Color tertiaryColor = AppColors.info;
  static const Color errorColor = AppColors.error;

  static ThemeData get lightTheme {
    final colorScheme = ColorScheme(
      brightness: Brightness.light,
      primary: AppColors.primary,
      onPrimary: Colors.white,
      primaryContainer: AppColors.lightEmerald,
      onPrimaryContainer: AppColors.deepEmerald,
      secondary: AppColors.deepEmerald,
      onSecondary: Colors.white,
      secondaryContainer: AppColors.lightEmerald,
      onSecondaryContainer: AppColors.deepEmerald,
      tertiary: AppColors.info,
      onTertiary: Colors.white,
      tertiaryContainer: AppColors.infoContainer,
      onTertiaryContainer: AppColors.info,
      error: AppColors.error,
      onError: Colors.white,
      errorContainer: AppColors.errorContainer,
      onErrorContainer: AppColors.error,
      surface: AppColors.surface,
      onSurface: AppColors.textPrimary,
      onSurfaceVariant: AppColors.textMuted,
      surfaceContainerLowest: AppColors.surface,
      surfaceContainerLow: AppColors.background,
      surfaceContainer: AppColors.background,
      surfaceContainerHigh: AppColors.background,
      surfaceContainerHighest: AppColors.background,
      outline: AppColors.border,
      outlineVariant: AppColors.border,
      inverseSurface: AppColors.textPrimary,
      onInverseSurface: Colors.white,
      inversePrimary: AppColors.lightEmerald,
      shadow: Colors.black,
      scrim: Colors.black,
      surfaceTint: Colors.transparent,
    );

    final baseTextTheme = ThemeData.light().textTheme.apply(
      bodyColor: AppColors.textPrimary,
      displayColor: AppColors.textPrimary,
    );
    final textTheme = baseTextTheme.copyWith(
      headlineSmall: baseTextTheme.headlineSmall?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      titleLarge: baseTextTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      titleMedium: baseTextTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
      titleSmall: baseTextTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    );

    const borderRadius = BorderRadius.all(Radius.circular(10));

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      textTheme: textTheme,
      scaffoldBackgroundColor: AppColors.background,
      dividerTheme: const DividerThemeData(
        color: AppColors.border,
        thickness: 1,
        space: 1,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        centerTitle: false,
        shape: Border(bottom: BorderSide(color: AppColors.border, width: 1)),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppColors.border, width: 1),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        hintStyle: const TextStyle(color: AppColors.textSecondary),
        labelStyle: const TextStyle(color: AppColors.textMuted),
        border: const OutlineInputBorder(
          borderRadius: borderRadius,
          borderSide: BorderSide(color: AppColors.border),
        ),
        enabledBorder: const OutlineInputBorder(
          borderRadius: borderRadius,
          borderSide: BorderSide(color: AppColors.border),
        ),
        focusedBorder: const OutlineInputBorder(
          borderRadius: borderRadius,
          borderSide: BorderSide(color: AppColors.primary, width: 2),
        ),
        errorBorder: const OutlineInputBorder(
          borderRadius: borderRadius,
          borderSide: BorderSide(color: AppColors.error),
        ),
        focusedErrorBorder: const OutlineInputBorder(
          borderRadius: borderRadius,
          borderSide: BorderSide(color: AppColors.error, width: 2),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, 44),
          elevation: 0,
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, 44),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.deepEmerald,
          minimumSize: const Size(0, 44),
          side: const BorderSide(color: AppColors.border),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.primary,
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(foregroundColor: AppColors.textMuted),
      ),
      dataTableTheme: DataTableThemeData(
        headingRowColor: const WidgetStatePropertyAll(AppColors.background),
        headingTextStyle: const TextStyle(
          color: AppColors.textMuted,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
        dataTextStyle: const TextStyle(
          color: AppColors.textPrimary,
          fontSize: 13,
        ),
        dividerThickness: 1,
        horizontalMargin: 16,
        columnSpacing: 24,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.surface,
        selectedColor: AppColors.lightEmerald,
        secondarySelectedColor: AppColors.lightEmerald,
        side: const BorderSide(color: AppColors.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        labelStyle: const TextStyle(
          color: AppColors.textPrimary,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        secondaryLabelStyle: const TextStyle(
          color: AppColors.deepEmerald,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
        checkmarkColor: AppColors.deepEmerald,
      ),
      tabBarTheme: const TabBarThemeData(
        labelColor: AppColors.primary,
        unselectedLabelColor: AppColors.textMuted,
        indicatorColor: AppColors.primary,
        dividerColor: AppColors.border,
        labelStyle: TextStyle(fontWeight: FontWeight.w600),
        unselectedLabelStyle: TextStyle(fontWeight: FontWeight.w500),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        titleTextStyle: const TextStyle(
          color: AppColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: const TextStyle(
          color: AppColors.textPrimary,
          fontSize: 14,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.textPrimary,
        contentTextStyle: const TextStyle(color: Colors.white),
        actionTextColor: AppColors.lightEmerald,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.primary,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.white;
          return null;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return AppColors.primary;
          }
          return null;
        }),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return AppColors.primary;
          }
          return null;
        }),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return AppColors.primary;
          }
          return null;
        }),
      ),
      navigationRailTheme: const NavigationRailThemeData(
        backgroundColor: AppColors.surface,
        selectedIconTheme: IconThemeData(color: AppColors.deepEmerald),
        unselectedIconTheme: IconThemeData(color: AppColors.textMuted),
        selectedLabelTextStyle: TextStyle(
          color: AppColors.deepEmerald,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelTextStyle: TextStyle(color: AppColors.textMuted),
        indicatorColor: AppColors.lightEmerald,
      ),
      drawerTheme: const DrawerThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      listTileTheme: const ListTileThemeData(
        selectedColor: AppColors.deepEmerald,
        selectedTileColor: AppColors.lightEmerald,
        iconColor: AppColors.textMuted,
        textColor: AppColors.textPrimary,
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: const WidgetStatePropertyAll(AppColors.surface),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: AppColors.border),
            ),
          ),
        ),
      ),
      dropdownMenuTheme: const DropdownMenuThemeData(
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: AppColors.surface,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AppColors.border),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: AppColors.textPrimary,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: const TextStyle(color: Colors.white, fontSize: 12),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
    );
  }
}
