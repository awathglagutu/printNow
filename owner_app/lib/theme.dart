import 'package:flutter/material.dart';

import 'models/print_job.dart';

const _seed = Color(0xFF087E78); // matches the web portal's teal

ThemeData buildTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(seedColor: _seed, brightness: brightness);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: scheme.onSurface, letterSpacing: -0.4),
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLow,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
    ),
  );
}

/// Semantic colours: amber = waiting, blue = printing, emerald = done,
/// rose = failed/rejected, violet = COLOR print, slate = B&W.
class Tones {
  const Tones._(this.dark);
  final bool dark;

  static Tones of(BuildContext context) => Tones._(Theme.of(context).brightness == Brightness.dark);

  Color get amber => dark ? const Color(0xFFF6C35B) : const Color(0xFFB45309);
  Color get blue => dark ? const Color(0xFF7AA7FF) : const Color(0xFF2563EB);
  Color get emerald => dark ? const Color(0xFF34D399) : const Color(0xFF047857);
  Color get rose => dark ? const Color(0xFFFB7185) : const Color(0xFFE11D48);
  Color get violet => dark ? const Color(0xFFA78BFA) : const Color(0xFF6D28D9);
  Color get slate => dark ? const Color(0xFF94A3B8) : const Color(0xFF475569);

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
  Color soft(Color color) => color.withValues(alpha: dark ? 0.22 : 0.12);
}
