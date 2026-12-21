import 'package:clashx/utils/adaptive_columns.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (minWidth, gap) in [(220.0, 12.0), (230.0, 14.0)]) {
    test('cards of width $minWidth wrap at the exact gap boundary', () {
      int columns(double width) =>
          adaptiveColumnCount(width: width, minItemWidth: minWidth, gap: gap);

      expect(columns(minWidth - 1), 1);
      for (final count in [2, 3, 4, 5, 7]) {
        final requiredWidth = count * minWidth + (count - 1) * gap;
        expect(columns(requiredWidth - 0.1), count - 1);
        expect(columns(requiredWidth), count);
      }
    });
  }
}
