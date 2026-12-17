import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The app's shared responsive convention (Phase E8, finding F-3).
///
/// Before E8 exactly one breakpoint existed in the whole UI — the
/// dashboard's ad-hoc `< 900` check — while the POS, the dialogs and
/// the pseudo-table pages had no designed behaviour at narrow widths
/// at all. The convention is deliberately minimal and extends the
/// dashboard's existing threshold rather than inventing a competing
/// one:
///
/// * an available width of [compact] (900) or more is *regular*;
/// * below it, layouts are *compact* and must adapt: fewer/narrower
///   fixed elements, width-derived grid columns, scrollable dialog
///   bodies.
///
/// Widths are always the AVAILABLE width (what a LayoutBuilder
/// reports for the region being laid out), never the raw window
/// width: inside the app shell the sidebar already consumed its
/// share before a page sees a single pixel.
class AppBreakpoints {
  const AppBreakpoints._();

  /// The one breakpoint: available width below this is compact.
  static const double compact = 900;

  static bool isCompactWidth(double availableWidth) => availableWidth < compact;

  /// C-10: window-width boundaries for the app SHELL's form factor —
  /// mobile below [mobile] (600), tablet from [mobile] up to
  /// [desktop] (1024), desktop from [desktop] up.
  ///
  /// Unlike [compact], these are WINDOW widths, and they exist only
  /// at the shell boundary: the shell is what decides how much
  /// chrome (full sidebar / compact rail / drawer) it may spend
  /// before any page sees a pixel, so the raw window width is the
  /// correct input there. Page code must keep using [compact] on
  /// available width — never these constants.
  static const double mobile = 600;
  static const double desktop = 1024;

  /// The shell form factor for a window of [windowWidth] logical
  /// pixels (see [mobile] / [desktop]).
  static ShellFormFactor shellFormFactor(double windowWidth) {
    if (windowWidth < mobile) return ShellFormFactor.mobile;
    if (windowWidth < desktop) return ShellFormFactor.tablet;
    return ShellFormFactor.desktop;
  }
}

/// The app shell's form factor for a given window width (C-10).
/// Decided once, at the shell boundary, from
/// [AppBreakpoints.shellFormFactor].
enum ShellFormFactor { mobile, tablet, desktop }

/// The width a fixed-width dialog may actually use on this screen
/// (Phase E8, finding F-14).
///
/// Dialogs were built with fixed content widths (700 for goods
/// receiving, 640 for patient details) that overflow viewports
/// narrower than ~740 px — on web a window can be any size. The
/// desired width is preserved on roomy screens and clamped to the
/// viewport, leaving room for the dialog's own inset padding
/// (40 px per side) and content padding (24 px per side), so the
/// [desired] value keeps meaning "content width" exactly as the
/// existing `SizedBox(width: …)` sites intend.
double clampedDialogWidth(BuildContext context, double desired) {
  final viewportWidth = MediaQuery.sizeOf(context).width;
  const reserved = 40.0 * 2 + 24.0 * 2;
  final maxContentWidth = viewportWidth - reserved;
  if (maxContentWidth <= 0) return desired;
  return math.min(desired, maxContentWidth);
}
