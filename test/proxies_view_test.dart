import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/views/proxies_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:clashx/ui/widgets/proxy_node_card.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _mount(
  WidgetTester tester, {
  required bool mobile,
  double desktopWidth = 960,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = mobile
      ? const Size(390, 750)
      : Size(desktopWidth, 600);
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
      for (final name in ['东京', '巴黎'])
        ProxyGroup(
          name: name,
          type: 'Selector',
          now: '$name 01',
          all: ['$name 01'],
          nodes: [ProxyEntry(name: '$name 01', type: 'Trojan')],
        ),
    ];
  if (mobile) controller.toggleMobileSearch();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildCxTheme(dark: false).copyWith(
        platform: mobile ? TargetPlatform.android : TargetPlatform.linux,
      ),
      home: AppScope(
        controller: controller,
        child: Material(
          child: ProxiesView(
            isMobile: mobile,
            onCloseMobileSearch: mobile ? () {} : null,
          ),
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

  testWidgets('mobile tabs show only group names, selected or not', (
    tester,
  ) async {
    await _mount(tester, mobile: true);
    final labels = find.descendant(
      of: find.byType(CxChip),
      matching: find.byType(Text),
    );
    for (final name in ['自动选择', '东京']) {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      expect(tester.widgetList<Text>(labels).map((text) => text.data), [
        '自动选择',
        '东京',
        '巴黎',
      ]);
    }
  });

  for (final mobile in [true, false]) {
    final platform = mobile ? 'Mobile' : 'Desktop/web';
    testWidgets(
      '$platform group pages slide in tab order under a fixed toolbar',
      (tester) async {
        await _mount(tester, mobile: mobile);
        final tabs = find.text('自动选择');
        final search = find.byType(TextField);
        final speed = find.byTooltip('一键测速');
        final fixed = [tabs, search, speed].map(tester.getCenter).toList();
        final original = find.text('香港线路 0');
        final target = find.text('巴黎 01');
        final left = tester.getTopLeft(original).dx;
        final width = tester.getSize(find.byType(ListView)).width;
        await tester.tap(find.text('巴黎'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final outgoing = tester.getTopLeft(original).dx;
        expect(outgoing, lessThan(left));
        expect(tester.getTopLeft(target).dx, closeTo(outgoing + width, 0.1));
        expect(find.text('东京 01'), findsNothing);
        expect([tabs, search, speed].map(tester.getCenter), fixed);
        await tester.pumpAndSettle();
        expect(find.byType(ListView), findsOneWidget);
        expect(tester.getTopLeft(target).dx, left);
        await tester.tap(tabs);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(tester.getTopLeft(target).dx, greaterThan(left));
        expect(tester.getTopLeft(original).dx, lessThan(left));
        await tester.tap(find.text('东京'));
        await tester.pumpAndSettle();
        expect(find.text('东京 01').hitTestable(), findsOneWidget);
        expect(find.byType(ListView), findsOneWidget);
      },
    );

    testWidgets('$platform group pages remember individual scroll positions', (
      tester,
    ) async {
      await _mount(tester, mobile: mobile);
      final first = find.text('香港线路 0');
      await tester.drag(find.byType(ListView), const Offset(0, -510));
      await tester.pumpAndSettle();
      final scrollable = find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      );
      double position() =>
          tester.state<ScrollableState>(scrollable).position.pixels;
      final offset = position();
      expect(offset, greaterThan(0));
      await tester.tap(find.text('东京'));
      await tester.pumpAndSettle();
      expect(position(), 0);
      await tester.tap(find.text('自动选择'));
      await tester.pumpAndSettle();
      expect(position(), closeTo(offset, 0.1));
      expect(first.hitTestable(), findsNothing);
    });

    testWidgets('$platform nodes use independent cards and fixed filters', (
      tester,
    ) async {
      await _mount(tester, mobile: mobile);
      expect(find.text(mobile ? '搜索节点或协议' : '筛选节点'), findsOneWidget);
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
      expect(rect.height, closeTo(mobile ? 67 : 68, 1));
      expect(
        tester.widget<Text>(find.text('VLESS')).style!.fontSize,
        mobile ? 12 : 11,
      );
      expect(next.height, rect.height);
      final name = tester.getRect(find.text('香港线路 0'));
      final protocol = tester.getRect(find.text('VLESS'));
      final latency = tester.getRect(find.text('20 ms'));
      if (mobile) {
        expect(rect.left, 16);
        expect(rect.width, 358);
        expect(next.top - rect.bottom, 8);
        expect(latency.right, closeTo(rect.right - 17, 0.1));
        expect(tester.widget<Text>(find.text('香港线路 0')).style!.fontSize, 14);
      } else {
        expect(rect.top, next.top);
        expect(next.left - rect.right, closeTo(12, 0.1));
        expect(name.left, closeTo(rect.left + 15, 0.1));
        expect(protocol.left, closeTo(rect.left + 15, 0.1));
        expect(protocol.center.dy, closeTo(latency.center.dy, 0.1));
        expect(latency.right, closeTo(rect.right - 15, 0.1));
        expect(protocol.right, lessThan(latency.left));
        expect(name.bottom, lessThan(protocol.top));
        expect(
          tester.getRect(find.byType(ProxyNodeCard).at(3)).right,
          closeTo(940, 0.1),
        );
        expect(
          tester.getRect(find.byType(ProxyNodeCard).at(3)).top,
          closeTo(rect.top, 0.1),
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
    });
  }

  for (final mobile in [true, false]) {
    testWidgets(
      '${mobile ? 'mobile' : 'desktop'} node cards show untested, loading, latency and timeout states',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(mobile ? 390 : 960, 320);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final node = ProxyEntry(name: 'HK-X', type: 'Vless');
        var cardTaps = 0;
        Widget card({
          required bool testing,
          int? delay,
          bool unifiedDelay = false,
        }) {
          return MaterialApp(
            theme: buildCxTheme(dark: false).copyWith(
              platform: mobile ? TargetPlatform.android : TargetPlatform.linux,
            ),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: mobile ? 390 : 360,
                  child: ProxyNodeCard(
                    node: delay == null ? node : node.withDelay(delay),
                    mobile: mobile,
                    selected: false,
                    testing: testing,
                    unifiedDelay: unifiedDelay,
                    onTap: () => cardTaps++,
                  ),
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(card(testing: false));
        expect(find.byTooltip('点击测速'), findsNothing);
        expect(find.byIcon(LucideIcons.zap), findsNothing);
        expect(find.byIcon(LucideIcons.activity), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        final placeholder = tester.widget<Icon>(
          find.byIcon(LucideIcons.activity),
        );
        expect(placeholder.size, 14);
        expect(placeholder.color, CxColors.light.text3);
        expect(
          tester
              .widget<Opacity>(
                find.ancestor(
                  of: find.byIcon(LucideIcons.activity),
                  matching: find.byType(Opacity),
                ),
              )
              .opacity,
          0.45,
        );
        await tester.tap(find.byIcon(LucideIcons.activity));
        await tester.pump();
        expect(cardTaps, 1);
        expect(find.byType(CircularProgressIndicator), findsNothing);

        await tester.pumpWidget(card(testing: true));
        expect(find.byIcon(LucideIcons.activity), findsNothing);
        expect(find.byIcon(LucideIcons.zap), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('--'), findsNothing);

        await tester.pumpWidget(card(testing: true, delay: 25));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('25 ms'), findsNothing);

        await tester.pumpWidget(card(testing: false, delay: 25));
        expect(find.byTooltip('点击测速'), findsNothing);
        expect(find.byIcon(LucideIcons.activity), findsNothing);
        expect(find.byIcon(LucideIcons.zap), findsNothing);
        expect(find.text('25 ms'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          tester.widget<Text>(find.text('25 ms')).style!.color,
          CxColors.light.good,
        );

        await tester.pumpWidget(card(testing: false, delay: 999));
        expect(
          tester.widget<Text>(find.text('999 ms')).style!.color,
          CxColors.light.good,
        );

        await tester.pumpWidget(card(testing: false, delay: 1000));
        expect(
          tester.widget<Text>(find.text('1000 ms')).style!.color,
          CxColors.light.warn,
        );

        await tester.pumpWidget(
          card(testing: false, delay: 599, unifiedDelay: true),
        );
        expect(
          tester.widget<Text>(find.text('599 ms')).style!.color,
          CxColors.light.good,
        );

        await tester.pumpWidget(
          card(testing: false, delay: 600, unifiedDelay: true),
        );
        expect(
          tester.widget<Text>(find.text('600 ms')).style!.color,
          CxColors.light.warn,
        );

        await tester.pumpWidget(card(testing: false, delay: 0));
        expect(find.text('超时'), findsOneWidget);
        expect(
          tester.widget<Text>(find.text('超时')).style!.color,
          CxColors.light.bad,
        );

        await tester.pumpWidget(
          card(testing: false, delay: 0, unifiedDelay: true),
        );
        expect(
          tester.widget<Text>(find.text('超时')).style!.color,
          CxColors.light.bad,
        );
      },
    );
  }

  testWidgets('desktop node grid adapts its card count to available width', (
    tester,
  ) async {
    await _mount(tester, mobile: false, desktopWidth: 780);
    final cards = find.byType(ProxyNodeCard);
    final first = tester.getRect(cards.at(0));
    final second = tester.getRect(cards.at(1));
    final third = tester.getRect(cards.at(2));
    final fourth = tester.getRect(cards.at(3));
    expect(second.top, closeTo(first.top, 0.1));
    expect(third.top, closeTo(first.top, 0.1));
    expect(second.left - first.right, closeTo(12, 0.1));
    expect(third.right, closeTo(760, 0.1));
    expect(fourth.top, greaterThan(first.bottom));
    expect(fourth.left, closeTo(first.left, 0.1));
  });
}
