import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/widgets/indicators.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('latency colors follow the effective unified-delay mode', () {
    final cx = CxColors.light;
    for (final timeout in [-5, 0]) {
      expect(latencyColor(cx, timeout), cx.bad);
      expect(latencyColor(cx, timeout, unifiedDelay: true), cx.bad);
    }
    expect(latencyColor(cx, 599), cx.good);
    expect(latencyColor(cx, 999), cx.good);
    expect(latencyColor(cx, 1000), cx.warn);
    expect(latencyColor(cx, 5000), cx.warn);
    expect(latencyColor(cx, 500, unifiedDelay: true), cx.good);
    expect(latencyColor(cx, 599, unifiedDelay: true), cx.good);
    expect(latencyColor(cx, 600, unifiedDelay: true), cx.warn);
    expect(latencyColor(cx, 5000, unifiedDelay: true), cx.warn);
  });
}
