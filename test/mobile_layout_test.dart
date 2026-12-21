import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/shells/mobile_shell.dart';
import 'package:clashx/ui/views/profiles/profile_editor_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:clashx/utils/format.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _mount(WidgetTester tester, AppController controller) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildCxTheme(dark: false),
      home: AppScope(
        controller: controller,
        child: const Material(
          type: MaterialType.transparency,
          child: MobileShell(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'portrait keyboard does not push the test FAB above it and keeps the last node reachable',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(392, 760);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetPadding();
        tester.view.resetViewPadding();
        tester.view.resetViewInsets();
        debugDefaultTargetPlatformOverride = null;
      });
      final nodes = [
        for (var i = 0; i < 16; i++)
          ProxyEntry(name: 'Node $i', type: 'Shadowsocks', delay: 20 + i),
      ];
      final c = AppController()
        ..loaded = true
        ..activeTab = 'proxies'
        ..profiles = [
          Profile(
            id: 'p',
            name: 'Test',
            rawYaml: starterRawYaml,
            updatedAt: DateTime(2026),
          ),
        ]
        ..activeGroup = 'Default'
        ..proxyGroups = [
          ProxyGroup(
            name: 'Default',
            type: 'Selector',
            now: nodes.first.name,
            all: nodes.map((node) => node.name).toList(),
            nodes: nodes,
          ),
        ];
      addTearDown(c.dispose);
      await _mount(tester, c);
      final fab = find.byTooltip('一键测速');
      final nav = find.byKey(const ValueKey('mobile-bottom-nav'));
      final before = tester.getRect(fab);
      final navBefore = tester.getRect(nav);
      await tester.tap(find.byTooltip('搜索节点'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextField));
      tester.view.padding = const FakeViewPadding();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      final after = tester.getRect(fab);
      expect(after, before);
      expect(tester.getRect(nav), navBefore);
      expect(after.top, greaterThan(760 - 300));
      await tester.drag(find.byType(ListView), const Offset(0, -2400));
      await tester.pumpAndSettle();
      final last = tester.getRect(find.text('Node 15'));
      expect(last.bottom, lessThanOrEqualTo(760 - 300));
      expect(tester.takeException(), isNull);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(tester.getRect(fab), before);
      expect(tester.getRect(nav), navBefore);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'home FAB and tab bar stay anchored while keyboard opens and closes',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(392, 740);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetPadding();
        tester.view.resetViewPadding();
        tester.view.resetViewInsets();
        debugDefaultTargetPlatformOverride = null;
      });
      final c = AppController()..loaded = true;
      addTearDown(c.dispose);
      await _mount(tester, c);
      final fab = tester.getRect(find.byTooltip('连接 VPN'));
      final nav = tester.getRect(
        find.byKey(const ValueKey('mobile-bottom-nav')),
      );
      final traffic = tester.getRect(find.text('本次流量'));
      expect(find.text('首页').hitTestable(), findsOneWidget);
      tester.view.padding = const FakeViewPadding();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      expect(tester.getRect(find.byTooltip('连接 VPN')), fab);
      expect(
        tester.getRect(find.byKey(const ValueKey('mobile-bottom-nav'))),
        nav,
      );
      expect(tester.getRect(find.text('本次流量')), traffic);
      await tester.pumpAndSettle();
      tester.view.padding = const FakeViewPadding(bottom: 24);
      tester.view.resetViewInsets();
      await tester.pump();
      expect(tester.getRect(find.byTooltip('连接 VPN')), fab);
      expect(
        tester.getRect(find.byKey(const ValueKey('mobile-bottom-nav'))),
        nav,
      );
      expect(tester.getRect(find.text('本次流量')), traffic);
      expect(find.text('首页').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'short three-button layout keeps the profile strip above the power FAB',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(392, 712);
      tester.view.padding = const FakeViewPadding(top: 24);
      addTearDown(() {
        tester.view.resetPadding();
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        debugDefaultTargetPlatformOverride = null;
      });
      final c = AppController()
        ..loaded = true
        ..lanIp = '10.0.2.15'
        ..profiles = [
          Profile(
            id: 'p',
            name: 'Xin',
            rawYaml: starterRawYaml,
            updatedAt: DateTime(2026),
          ),
        ]
        ..activeProfileId = 'p';
      addTearDown(c.dispose);
      await _mount(tester, c);
      final card = tester.getRect(
        find.ancestor(of: find.text('Xin'), matching: find.byType(GlassCard)),
      );
      final fab = tester.getRect(find.byTooltip('连接 VPN'));
      expect(card.bottom, lessThanOrEqualTo(fab.top));
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'editor shrinks above the keyboard while the save action stays visible',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(392, 760);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewInsets();
        debugDefaultTargetPlatformOverride = null;
      });
      final profile = Profile(
        id: 'p',
        name: 'Starter',
        rawYaml: starterRawYaml,
        updatedAt: DateTime(2026),
      );
      final c = AppController()
        ..loaded = true
        ..profiles = [profile]
        ..activeProfileId = profile.id;
      c.openEditor(profile.id);
      addTearDown(c.dispose);
      await _mount(tester, c);
      expect(find.byType(ProfileEditorView), findsOneWidget);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      final save = tester.getRect(find.text('保存'));
      expect(save.bottom, lessThanOrEqualTo(760 - 300));
      final editor = tester.getRect(find.byType(TextField));
      expect(editor.bottom, lessThanOrEqualTo(760 - 300));
      expect(editor.height, greaterThan(60));
      expect(tester.takeException(), isNull);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
