import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/widgets/indicators.dart';
import 'package:flutter/material.dart';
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

  testWidgets('signal bars scale to the active latency thresholds', (
    tester,
  ) async {
    Future<List<Color?>> bars(int? delay, {bool unified = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildCxTheme(dark: false),
          home: Scaffold(
            body: SignalBars(delay: delay, unifiedDelay: unified),
          ),
        ),
      );
      return tester
          .widgetList<Container>(
            find.descendant(
              of: find.byType(SignalBars),
              matching: find.byType(Container),
            ),
          )
          .map((c) => (c.decoration! as BoxDecoration).color)
          .toList();
    }

    final cx = CxColors.light;
    final off = cx.borderStrong;
    expect(await bars(299), [cx.good, cx.good, cx.good]);
    expect(await bars(300), [cx.good, cx.good, off]);
    expect(await bars(599), [cx.good, cx.good, off]);
    expect(await bars(600), [cx.good, off, off]);
    expect(await bars(999), [cx.good, off, off]);
    expect(await bars(1000), [cx.warn, off, off]);

    expect(await bars(199, unified: true), [cx.good, cx.good, cx.good]);
    expect(await bars(200, unified: true), [cx.good, cx.good, off]);
    expect(await bars(399, unified: true), [cx.good, cx.good, off]);
    expect(await bars(400, unified: true), [cx.good, off, off]);
    expect(await bars(599, unified: true), [cx.good, off, off]);
    expect(await bars(600, unified: true), [cx.warn, off, off]);
    expect(await bars(999, unified: true), [cx.warn, off, off]);

    expect(await bars(0), [off, off, off]);
    expect(await bars(0, unified: true), [off, off, off]);
    expect(await bars(null), [off, off, off]);
  });
}
