import 'package:clashx/utils/adaptive_columns.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('column count grows only when another minimum-width card fits', () {
    int columns(double width, double minItemWidth, double gap) =>
        adaptiveColumnCount(width: width, minItemWidth: minItemWidth, gap: gap);

    expect(columns(219, 220, 12), 1);
    expect(columns(220, 220, 12), 1);
    expect(columns(452, 220, 12), 2);
    expect(columns(451.9, 220, 12), 1);
    expect(columns(684, 220, 12), 3);
    expect(columns(920, 220, 12), 4);
    expect(columns(1160, 220, 12), 5);
    expect(columns(920, 230, 14), 3);
    expect(columns(962, 230, 14), 4);
    expect(columns(1160, 230, 14), 4);
    expect(columns(1206, 230, 14), 5);
    expect(columns(1800, 230, 14), 7);
  });
}
