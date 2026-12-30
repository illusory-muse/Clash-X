import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/views/proxies/proxies_view.dart';
import 'package:clashx/ui/views/proxies/proxy_node_card.dart';
import 'package:clashx/ui/widgets/action_fab.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _mount(
  WidgetTester tester, {
  required bool mobile,
  bool webWithoutProfiles = false,
  String groupType = 'Selector',
  int extraGroups = 0,
}) async {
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
  final target = webWithoutProfiles ? CoreTarget.web : null;
  final controller = AppController(target: target)
    ..loaded = true
    ..activeTab = 'proxies'
    ..profiles = [
      if (!webWithoutProfiles)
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
        type: groupType,
        now: nodes.first.name,
        nodes: nodes,
      ),
      for (final name in ['东京', '巴黎'])
        ProxyGroup(
          name: name,
          type: 'Selector',
          now: '$name 01',
          nodes: [ProxyEntry(name: '$name 01', type: 'Trojan')],
        ),
      for (var i = 0; i < extraGroups; i++)
        ProxyGroup(
          name: '扩展分组 $i',
          type: 'Selector',
          now: '扩展节点 $i',
          nodes: [ProxyEntry(name: '扩展节点 $i', type: 'Trojan')],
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

  testWidgets('web shows server groups without local profiles', (tester) async {
    await _mount(tester, mobile: false, webWithoutProfiles: true);
    expect(find.text('自动选择'), findsOneWidget);
    expect(find.text('香港线路 0').hitTestable(), findsOneWidget);
    expect(find.text('添加配置'), findsNothing);
  });

  testWidgets('a retained list explains why nodes are read-only', (
    tester,
  ) async {
    await _mount(tester, mobile: false);
    expect(find.text('内核暂不可用，当前节点仅供查看'), findsOneWidget);
    for (final card in tester.widgetList<ProxyNodeCard>(
      find.byType(ProxyNodeCard),
    )) {
      expect(card.onTap, isNull);
    }
    expect(tester.widget<ActionFab>(find.byType(ActionFab)).onTap, isNull);
  });

  testWidgets('non-selectable groups stay clean and toast on tap', (
    tester,
  ) async {
    await _mount(tester, mobile: true, groupType: 'URLTest');
    expect(find.textContaining('由内核管理'), findsNothing);
    final target = find.byKey(const ValueKey('香港线路 1'));
    expect(tester.widget<ProxyNodeCard>(target).onTap, isNotNull);
    await tester.tap(target);
    await tester.pump();
    final controller = AppScope.read(
      tester.element(find.byType(ProxiesView)),
    );
    expect(controller.toastNotifier.value?.message, '自动测速分组由内核切换');
  });

  testWidgets('desktop group strip keeps both rounded ends when groups overflow', (
    tester,
  ) async {
    await _mount(tester, mobile: false, extraGroups: 12);
    final tabs = find.byType(PillTabs<String>);
    final rect = tester.getRect(tabs);
    final search = tester.getRect(find.byType(TextField));
    expect(rect.left, 20);
    expect(rect.right, lessThanOrEqualTo(search.left - 8));
    final scrollable = find.descendant(
      of: tabs,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('扩展分组 11').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop group strip scrolls with the mouse wheel', (tester) async {
    await _mount(tester, mobile: false, extraGroups: 12);
    final tabs = find.byType(PillTabs<String>);
    final scrollable = find.descendant(
      of: tabs,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(tabs)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await tester.pump();
    expect(position.pixels, greaterThan(0));
    final scrolled = position.pixels;
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -60)));
    await tester.pump();
    expect(position.pixels, lessThan(scrolled));
  });

  testWidgets('filtering and sorting do not notify the application shell', (
    tester,
  ) async {
    await _mount(tester, mobile: false);
    final controller = AppScope.read(tester.element(find.byType(ProxiesView)));
    var notifications = 0;
    controller.addListener(() => notifications++);
    await tester.enterText(find.byType(TextField), 'VLESS');
    await tester.pumpAndSettle();
    expect(find.byType(ProxyNodeCard), findsOneWidget);
    await tester.tap(find.byTooltip('按延迟排序'));
    await tester.pumpAndSettle();
    expect(controller.proxySortLatency, isTrue);
    expect(notifications, 0);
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
          bool switching = false,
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
                    switching: switching,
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

        await tester.pumpWidget(card(testing: true, switching: true));
        expect(find.text('切换中'), findsOneWidget);
        expect(
          tester.widget<GlassCard>(find.byType(GlassCard)).active,
          isFalse,
        );

        await tester.pumpWidget(card(testing: true));
        expect(find.text('切换中'), findsNothing);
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

  testWidgets('desktop resize keeps the first visible node in its row', (
    tester,
  ) async {
    await _mount(tester, mobile: false);
    tester.view.physicalSize = const Size(955, 600);
    await tester.pump();
    final cards = find.byType(ProxyNodeCard);
    Scrollable.of(tester.element(cards.first)).position.jumpTo(1600);
    await tester.pumpAndSettle();
    final first = cards.hitTestable().first;
    final anchor = tester.widget<ProxyNodeCard>(first).node.name;
    final top = tester.getTopLeft(first).dy;
    for (final width in [956.0, 955.0]) {
      tester.view.physicalSize = Size(width, 600);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(ValueKey(anchor))).dy,
        closeTo(top, 0.1),
      );
      expect(tester.getTopLeft(first).dy, closeTo(top, 0.1));
    }
  });

  testWidgets('node resize clamps at the end and remembers the group anchor', (
    tester,
  ) async {
    await _mount(tester, mobile: false);
    final cards = find.byType(ProxyNodeCard);
    ScrollPosition position() =>
        Scrollable.of(tester.element(cards.first)).position;
    position().jumpTo(position().maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.text('东京'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(1200, 600);
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动选择'));
    await tester.pumpAndSettle();
    expect(position().pixels, closeTo(position().maxScrollExtent, 0.1));
    expect(find.text('香港线路 99').hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(1500, 600);
    await tester.pumpAndSettle();
    expect(position().pixels, closeTo(position().maxScrollExtent, 0.1));
    expect(find.text('香港线路 99').hitTestable(), findsOneWidget);
  });

  testWidgets('new searches and sort changes start at the first result', (
    tester,
  ) async {
    await _mount(tester, mobile: false);
    final cards = find.byType(ProxyNodeCard);
    Future<void> scrollDown() async {
      Scrollable.of(tester.element(cards.first)).position.jumpTo(1200);
      await tester.pumpAndSettle();
    }

    String first() =>
        tester.widget<ProxyNodeCard>(cards.hitTestable().first).node.name;
    await scrollDown();
    await tester.enterText(find.byType(TextField), 'Shadowsocks');
    await tester.pumpAndSettle();
    expect(first(), '香港线路 1');
    await scrollDown();
    await tester.tap(find.byTooltip('按延迟排序'));
    await tester.pumpAndSettle();
    expect(first(), '香港线路 2');
    await scrollDown();
    await tester.tap(find.byTooltip('按延迟排序'));
    await tester.pumpAndSettle();
    expect(first(), '香港线路 1');
    await scrollDown();
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(first(), '香港线路 0');
  });

  testWidgets('desktop node grid adapts its card count to available width', (
    tester,
  ) async {
    await _mount(tester, mobile: false);
    final cards = find.byType(ProxyNodeCard);
    for (final (width, columns) in [(960.0, 4), (780.0, 3), (1200.0, 5)]) {
      tester.view.physicalSize = Size(width, 600);
      await tester.pump();
      final first = tester.getRect(cards.first);
      final last = tester.getRect(cards.at(columns - 1));
      final next = tester.getRect(cards.at(columns));
      expect(last.top, closeTo(first.top, 0.1));
      expect(last.right, closeTo(width - 20, 0.1));
      expect(next.top - first.bottom, closeTo(12, 0.1));
      expect(next.left, closeTo(first.left, 0.1));
    }
  });
}
