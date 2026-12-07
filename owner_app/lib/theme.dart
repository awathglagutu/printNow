import 'package:flutter/material.dart';

import 'models/print_job.dart';

/// Same palette as the customer page and the controller (static/styles.css):
/// light = teal on soft grey-white, dark = navy-slate with teal accents and
/// off-white primary buttons. Follows the phone's light / dark setting.
class _Palette {
  const _Palette({
    required this.canvas,
    required this.paper,
    required this.field,
    required this.raised,
    required this.raised2,
    required this.line,
    required this.outline,
    required this.ink,
    required this.muted,
    required this.teal,
    required this.tealInk,
    required this.tealSoft,
    required this.onTeal,
    required this.red,
    required this.violet,
    required this.selected,
    required this.buttonBg,
    required this.buttonInk,
    required this.snack,
    required this.snackInk,
  });

  final Color canvas, paper, field, raised, raised2, line, outline, ink, muted;
  final Color teal, tealInk, tealSoft, onTeal, red, violet, selected;
  final Color buttonBg, buttonInk, snack, snackInk;

  static const light = _Palette(
    canvas: Color(0xFFF1F5F7),
    paper: Color(0xFFFFFFFF),
    field: Color(0xFFF8FAFB),
    raised: Color(0xFFEEF2F5),
    raised2: Color(0xFFE3E9ED),
    line: Color(0xFFE1E7EB),
    outline: Color(0xFFC9D3D9),
    ink: Color(0xFF182532),
    muted: Color(0xFF6E7B86),
    teal: Color(0xFF087E78),
    tealInk: Color(0xFF07645F),
    tealSoft: Color(0xFFE5F4F2),
    onTeal: Color(0xFFFFFFFF),
    red: Color(0xFFB64343),
    violet: Color(0xFF5B3FD1),
    selected: Color(0xFFFFFFFF),
    buttonBg: Color(0xFF087E78),
    buttonInk: Color(0xFFFFFFFF),
    snack: Color(0xFF1D303B),
    snackInk: Color(0xFFFFFFFF),
  );

  static const dark = _Palette(
    canvas: Color(0xFF0B0F14),
    paper: Color(0xFF121820),
    field: Color(0xFF0D1218),
    raised: Color(0xFF171E27),
    raised2: Color(0xFF202834),
    line: Color(0xFF1F2731),
    outline: Color(0xFF2E3845),
    ink: Color(0xFFE6EBF0),
    muted: Color(0xFF8E9AA7),
    teal: Color(0xFF3CC7B9),
    tealInk: Color(0xFF5FD8CB),
    tealSoft: Color(0xFF12302F),
    onTeal: Color(0xFF0D1218),
    red: Color(0xFFF27A7D),
    violet: Color(0xFF8F74FF),
    selected: Color(0xFF262F3B),
    buttonBg: Color(0xFFE9EEF3),
    buttonInk: Color(0xFF0D1218),
    snack: Color(0xFF1E2630),
    snackInk: Color(0xFFE6EBF0),
  );
}

ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final p = dark ? _Palette.dark : _Palette.light;
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF087E78), brightness: brightness).copyWith(
    primary: p.teal,
    onPrimary: p.onTeal,
    primaryContainer: p.tealSoft,
    onPrimaryContainer: p.tealInk,
    secondaryContainer: p.tealSoft,
    onSecondaryContainer: p.tealInk,
    tertiary: p.violet,
    error: p.red,
    surface: p.canvas,
    onSurface: p.ink,
    onSurfaceVariant: p.muted,
    surfaceContainerLowest: p.field,
    surfaceContainerLow: p.paper,
    surfaceContainer: p.paper,
    surfaceContainerHigh: p.raised,
    surfaceContainerHighest: p.raised,
    outline: p.outline,
    outlineVariant: p.line,
    surfaceTint: Colors.transparent,
  );

  final radius11 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(11));
  const buttonText = TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.1);
  OutlineInputBorder inputBorder(Color color, [double width = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(11), borderSide: BorderSide(color: color, width: width));

  final theme = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: p.canvas,
    canvasColor: p.canvas,
    dividerColor: p.line,
    appBarTheme: AppBarTheme(
      backgroundColor: p.canvas,
      foregroundColor: p.ink,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: p.ink, letterSpacing: -0.6),
    ),
    cardTheme: CardThemeData(
      color: p.paper,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: p.line)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.paper,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 70,
      indicatorColor: dark ? p.selected : p.tealSoft,
      indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
            color: states.contains(WidgetState.selected) ? (dark ? Colors.white : p.tealInk) : p.muted,
          )),
      labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
            color: states.contains(WidgetState.selected) ? p.ink : p.muted,
          )),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.buttonBg,
        foregroundColor: p.buttonInk,
        disabledBackgroundColor: p.raised2,
        disabledForegroundColor: p.muted,
        shape: radius11,
        textStyle: buttonText,
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 18),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.ink,
        backgroundColor: p.raised,
        side: BorderSide(color: p.line),
        shape: radius11,
        textStyle: buttonText,
        minimumSize: const Size(44, 44),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: p.tealInk, shape: radius11, textStyle: buttonText),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: p.muted, shape: radius11),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected) ? p.selected : p.raised),
        foregroundColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected)
            ? (dark ? Colors.white : p.tealInk)
            : p.muted),
        side: WidgetStatePropertyAll(BorderSide(color: p.line)),
        shape: WidgetStatePropertyAll(radius11),
        textStyle: const WidgetStatePropertyAll(TextStyle(fontWeight: FontWeight.w600)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.field,
      hintStyle: TextStyle(color: p.muted),
      border: inputBorder(p.line),
      enabledBorder: inputBorder(p.line),
      focusedBorder: inputBorder(p.teal, 1.6),
      errorBorder: inputBorder(p.red),
      focusedErrorBorder: inputBorder(p.red, 1.6),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.raised,
      selectedColor: dark ? p.selected : p.tealSoft,
      side: BorderSide(color: p.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      labelStyle: TextStyle(color: p.ink, fontWeight: FontWeight.w600, fontSize: 12),
      checkmarkColor: dark ? Colors.white : p.tealInk,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.paper,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: p.paper,
      dragHandleColor: p.outline,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.snack,
      contentTextStyle: TextStyle(color: p.snackInk, fontSize: 14),
      actionTextColor: dark ? p.teal : const Color(0xFF7FE0D6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: dark ? const BorderSide(color: Color(0xFF2C3642)) : BorderSide.none,
      ),
    ),
    dividerTheme: DividerThemeData(color: p.line, thickness: 1, space: 1),
    listTileTheme: ListTileThemeData(iconColor: p.muted, shape: radius11),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? Colors.white : (dark ? p.muted : Colors.white)),
      trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? p.teal : p.raised2),
      trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? Colors.transparent : p.line),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: p.teal, linearTrackColor: p.tealSoft),
    badgeTheme: BadgeThemeData(backgroundColor: dark ? const Color(0xFFF0B54C) : const Color(0xFF966009), textColor: dark ? p.onTeal : Colors.white),
    popupMenuTheme: PopupMenuThemeData(
      color: p.paper,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: p.line)),
    ),
  );
  // Tighter, bolder headings, like the customer page.
  final text = theme.textTheme;
  return theme.copyWith(
    textTheme: text.copyWith(
      headlineSmall: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.6),
      titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.5),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleSmall: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
    ),
  );
}

/// Semantic colours: amber = waiting, blue = printing, emerald = done,
/// rose = failed/rejected, violet = COLOR print, slate = B&W.
/// Same values as the customer page (light and dark).
class Tones {
  const Tones._(this.dark);
  final bool dark;

  static Tones of(BuildContext context) => Tones._(Theme.of(context).brightness == Brightness.dark);

  Color get amber => dark ? const Color(0xFFF0B54C) : const Color(0xFF966009);
  Color get blue => dark ? const Color(0xFF86ACFF) : const Color(0xFF315D9B);
  Color get emerald => dark ? const Color(0xFF4FD39A) : const Color(0xFF19734E);
  Color get rose => dark ? const Color(0xFFF27A7D) : const Color(0xFFB64343);
  Color get violet => dark ? const Color(0xFF8F74FF) : const Color(0xFF5B3FD1);
  Color get slate => dark ? const Color(0xFFA6B2BF) : const Color(0xFF4B5966);

  Color status(JobStatus status) => switch (status) {
        JobStatus.pendingApproval => amber,
        JobStatus.queued => amber,
        JobStatus.printing || JobStatus.backsQueued || JobStatus.printingBack => blue,
        JobStatus.awaitingFlip => amber,
        JobStatus.finalCheck => violet,
        JobStatus.done => emerald,
        JobStatus.failed || JobStatus.rejected => rose,
        JobStatus.unknown => slate,
      };

  /// Soft background for a tinted chip or callout.
  Color soft(Color color) => color.withValues(alpha: dark ? 0.14 : 0.12);
}
