import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/views/control/control_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'support/memory_store.dart';

class _TabletController extends AppController {
  _TabletController()
    : super(target: CoreTarget.android, storage: MemoryStore());

  @override
  bool running = true;
  @override
  bool proxyMasterOn = false;
  @override
  String? coreError;
  @override
  bool reloadRequired = false;
  bool busy = false;
  @override
  bool get masterBusy => busy || super.masterBusy;
  @override
  int get downSpeed => 123 * 1024 * 1024;
  @override
  int get upSpeed => 100 * 1024 * 1024;
  @override
  int get downTotal => 101 * 1024 * 1024 * 1024;
  @override
  int get upTotal => 100 * 1024 * 1024 * 1024;

  int toggles = 0;
  int retries = 0;
  String? requestedMode;

  @override
  Future<void> togglePower() async {
    toggles++;
    proxyMasterOn = !proxyMasterOn;
    notifyListeners();
  }

  @override
  Future<void> reconnect() async => retries++;

  @override
  Future<void> setMode(String mode) async => requestedMode = mode;

  void publish() => notifyListeners();
}

Future<_TabletController> _open(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(490, 900);
  addTearDown(tester.view.reset);
  final c = _TabletController()..loaded = true;
  addTearDown(c.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildCxTheme(dark: false),
      home: AppScope(
        controller: c,
        child: Material(child: ControlView(controller: c, isMobile: false)),
      ),
    ),
  );
  return c;
}

void main() {
  testWidgets('tablet controls reflow with the width left by the sidebar', (
    tester,
  ) async {
    await _open(tester);
    Rect card(String label) =>
        tester.getRect(find.widgetWithText(GlassCard, label));
    for (final width in [490.0, 528.0, 728.0, 768.0, 1080.0]) {
      tester.view.physicalSize = Size(width, width < 700 ? 900 : 600);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('虚拟网卡'), findsNothing);
      expect(find.text('系统代理'), findsNothing);
      expect(find.byTooltip('连接 VPN').hitTestable(), findsOneWidget);
      expect(find.text('内网 IP').hitTestable(), findsOneWidget);
      expect(card('分应用代理').top, card('连接 VPN').top);
      expect(card('内网 IP').top, card('活跃连接').top);
      if (width < 700) {
        expect(card('出站模式').top, greaterThan(card('连接 VPN').bottom));
        expect(card('出站模式').width, card('本次流量').width);
      } else {
        expect(card('出站模式').top, card('连接 VPN').top);
        expect(card('本次流量').top, card('活跃连接').top);
      }
      expect(
        tester.getSize(find.byTooltip('重新检测出口')).height,
        greaterThanOrEqualTo(48),
      );
      final strip = find.byType(AppleSegmented<String>);
      final track = find
          .descendant(of: strip, matching: find.byType(DecoratedBox))
          .first;
      expect(tester.getSize(track).height, 36);
      expect(tester.getRect(track).bottom, card('出站模式').bottom - 15);
    }
  });

  testWidgets('compact mode segments keep the full tablet touch target', (
    tester,
  ) async {
    final c = await _open(tester);
    final center = tester.getCenter(find.text('全局'));
    for (final dy in [-23.0, 23.0]) {
      c.requestedMode = null;
      await tester.tapAt(center + Offset(0, dy));
      expect(c.requestedMode, 'global');
    }
  });

  testWidgets('large text and high traffic reflow without clipping controls', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _open(tester);
    for (final width in [490.0, 546.0, 660.0, 728.0, 1080.0]) {
      tester.view.physicalSize = Size(width, 1200);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('123.00'), findsOneWidget);
      expect(find.text('全局').hitTestable(), findsOneWidget);
    }
  });

  testWidgets('the whole VPN card toggles once and locks during a switch', (
    tester,
  ) async {
    final c = await _open(tester);
    void expectVpn(bool on) {
      expect(c.running, isTrue);
      expect(find.text(on ? '当前已连接' : '当前未连接'), findsOneWidget);
      final power = find.byIcon(LucideIcons.power);
      final cx = tester.element(power).cx;
      expect(tester.widget<Icon>(power).color, on ? Colors.white : cx.text2);
      final orbs = tester.widgetList<StatusOrb>(find.byType(StatusOrb));
      expect(orbs.map((orb) => orb.on), [on, on]);
    }

    expectVpn(false);
    final corner =
        tester.getTopRight(find.byTooltip('连接 VPN')) + const Offset(-10, 10);
    await tester.tapAt(corner);
    await tester.pump();
    expect(c.toggles, 1);
    expect(find.text('断开 VPN'), findsOneWidget);
    expectVpn(true);

    c
      ..busy = true
      ..publish();
    await tester.pump();
    expect(find.text('处理中…'), findsOneWidget);
    await tester.tapAt(corner);
    expect(c.toggles, 1);
    c
      ..busy = false
      ..publish();
    await tester.pump();
    await tester.tap(find.text('断开 VPN'));
    await tester.pump();
    expect(c.toggles, 2);
    expect(find.text('连接 VPN'), findsOneWidget);
    expectVpn(false);
  });

  testWidgets(
    'VPN state errors offer recovery without assuming disconnection',
    (tester) async {
      final c = await _open(tester);
      c
        ..running = false
        ..coreError = '暂时无法确认 VPN 状态'
        ..publish();
      await tester.pump();
      expect(find.text('当前未连接'), findsNothing);
      expect(find.text('状态待确认'), findsOneWidget);
      expect(find.text(c.coreError!), findsOneWidget);
      expect(find.text('重新连接并开启 VPN'), findsOneWidget);
      await tester.tap(find.text('重试'));
      expect(c.retries, 1);
      expect(c.toggles, 0);

      c
        ..reloadRequired = true
        ..publish();
      await tester.pump();
      expect(find.text('重新加载'), findsOneWidget);
      await tester.tap(find.text('等待恢复'));
      expect(c.toggles, 0);
      expect(find.text('全局').hitTestable(), findsNothing);
      await tester.tapAt(tester.getCenter(find.text('全局')));
      expect(c.requestedMode, isNull);
    },
  );

  testWidgets('routing and app selection use distinct controller actions', (
    tester,
  ) async {
    final c = await _open(tester);
    await tester.tap(find.text('全局'));
    expect(c.requestedMode, 'global');
    c
      ..settings = AppSettings(
        perAppProxy: true,
        perAppSelected: ['com.example.one'],
      )
      ..publish();
    await tester.pump();
    expect(find.text('白名单 · 已选 1 个应用'), findsOneWidget);
    await c.perApp.setMode('all');
    await tester.pump();
    expect(find.text('全部应用'), findsOneWidget);
    await tester.tap(find.text('分应用代理'));
    expect(c.activeTab, 'perapp');
    expect(c.toggles, 0);
  });
}
