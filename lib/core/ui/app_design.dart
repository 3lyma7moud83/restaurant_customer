import 'package:flutter/material.dart';

/// Shared presentation tokens. Brand colors and route motion remain independent.
abstract final class AppDesign {
  static const cardRadius = 20.0;
  static const fieldRadius = 14.0;
  static const buttonRadius = 16.0;
  static const dialogRadius = 24.0;
  static const sheetRadius = 28.0;
  static const controlHeight = 52.0;
  static const pagePadding = EdgeInsets.fromLTRB(16, 12, 16, 24);

  static List<BoxShadow> shadows(Color color, {bool lifted = false}) => [
        BoxShadow(
          color: color.withValues(alpha: lifted ? .07 : .045),
          blurRadius: lifted ? 20 : 16,
          offset: Offset(0, lifted ? 6 : 4),
        ),
      ];
}
