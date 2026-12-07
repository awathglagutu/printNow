import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Padding for bottom-sheet content: keeps buttons above the keyboard when it
/// is open, and above the Android gesture / navigation bar when it isn't.
EdgeInsets sheetPadding(BuildContext context, {double horizontal = 20, double bottom = 20}) {
  final keyboard = MediaQuery.viewInsetsOf(context).bottom;
  final systemBar = MediaQuery.viewPaddingOf(context).bottom;
  return EdgeInsets.fromLTRB(horizontal, 0, horizontal, bottom + math.max(keyboard, systemBar));
}
