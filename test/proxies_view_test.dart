import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/views/control_view.dart' show AppScope;
import 'package:clashx/ui/views/proxies_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:clashx/ui/widgets/proxy_node_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _mount(WidgetTester tester, {required bool mobile}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = mobile
      ? const Size(390, 750)
      : const Size(960, 600);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final nodes = List.generate(
    100,
    (i) => ProxyEntry(
      name: '香港线路 $i',
      type: i == 0 ? 'Vless' : 'Shadowsocks',
      delay: i == 1 ? 0 : i + 20,
    ),
  );
  final controller = AppController()
    ..loaded = true
    ..activeTab = 'proxies'
    ..profiles = [
      Profile(
        id: '1',
        name: 'Test',
        rawYaml: 'rules: []',
        updatedAt: DateTime(2026),
      ),
    ]
    ..activeGroup = '自动选择'
    ..proxyGroups = [
      ProxyGroup(
        name: '自动选择',
        type: 'Selector',
        now: nodes.first.name,
        all: nodes.map((n) => n.name).toList(),
        nodes: nodes,
      ),
    ];
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildCxTheme(dark: false),
      home: AppScope(
        controller: controller,
        child: Material(
          child: ProxiesView(isMobile: mobile, showMobileSearch: mobile),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('unused editor overlay can be disposed', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: CxSlideOverlay(overlay: null, child: SizedBox.expand()),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  for (final mobile in [true, false]) {
    testWidgets(
      '${mobile ? 'Mobile' : 'Desktop/web'} nodes use independent cards and fixed filters',
      (tester) async {
        await _mount(tester, mobile: mobile);
        expect(find.text('HK'), findsNothing);
        expect(find.text('超时'), findsOneWidget);
        expect(find.text('香港线路 99'), findsNothing);
        final first = find.byType(ProxyNodeCard).first;
        final second = find.byType(ProxyNodeCard).at(1);
        expect(
          tester
              .widget<GlassCard>(
                find.descendant(of: first, matching: find.byType(GlassCard)),
              )
              .active,
          isTrue,
        );
        final rect = tester.getRect(first);
        final next = tester.getRect(second);
        expect(rect.height, closeTo(mobile ? 64 : 89, 1));
        expect(next.height, rect.height);
        final bars = tester.getRect(find.byType(SignalBars).first);
        final latency = tester.getRect(find.text('20 ms'));
        if (mobile) {
          expect(rect.left, 16);
          expect(rect.width, 358);
          expect(next.top - rect.bottom, 8);
          expect(bars.left - latency.right, closeTo(10, 0.1));
          expect(tester.widget<Text>(find.text('香港线路 0')).style!.fontSize, 13);
          expect(tester.widget<Text>(find.text('VLESS')).style!.fontSize, 11);
        } else {
          expect(rect.top, next.top);
          expect(next.left - rect.right, closeTo(12, 0.1));
          expect(bars.right, lessThan(latency.left));
          expect(
            tester.getRect(find.byType(ProxyNodeCard).at(2)).right,
            closeTo(940, 0.1),
          );
        }
        final group = find.text('自动选择');
        final groupTop = tester.getTopLeft(group);
        final searchTop = tester.getTopLeft(find.byType(TextField));
        await tester.drag(find.byType(ListView), const Offset(0, -510));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(group), groupTop);
        expect(tester.getTopLeft(find.byType(TextField)), searchTop);
        expect(find.text('香港线路 0').hitTestable(), findsNothing);
        await tester.enterText(find.byType(TextField), 'VLESS');
        await tester.pumpAndSettle();
        expect(find.byType(ProxyNodeCard), findsOneWidget);
        expect(find.text('香港线路 0').hitTestable(), findsOneWidget);
      },
    );
  }
}
