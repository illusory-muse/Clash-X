import 'dart:math' as math;

/// Maximum number of items at least [minItemWidth] wide that fit in [width],
/// including [gap] between adjacent items.
int adaptiveColumnCount({
  required double width,
  required double minItemWidth,
  required double gap,
}) => math.max(1, ((width + gap) / (minItemWidth + gap)).floor());
