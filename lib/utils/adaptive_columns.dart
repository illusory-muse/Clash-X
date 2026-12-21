import 'dart:math' as math;

/// Fits as many columns as possible with [gap] between them. Below
/// [minItemWidth], a single column uses the available width.
int adaptiveColumnCount({
  required double width,
  required double minItemWidth,
  required double gap,
}) => math.max(1, ((width + gap) / (minItemWidth + gap)).floor());
