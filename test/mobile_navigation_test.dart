import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/shells/mobile_shell.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/widgets/segmented_controls.dart';
import 'package:clashx/utils/format.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';

void main() {
  testWidgets(
    'Android theme switch describes the current theme',
    (tester) async {
      final controller = AppController(storage: MemoryStore())
        ..activeTab = 'tools'
        ..loaded = true;
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildCxTheme(dark: false),
          home: AppScope(controller: controller, child: const MobileShell()),
        ),
      );
      expect(find.text('深色模式'), findsOneWidget);
      expect(find.text('当前为浅色主题'), findsOneWidget);
      await tester.tap(find.byType(MacSwitch));
      await tester.pumpAndSettle();
      expect(find.text('深色模式'), findsOneWidget);
      expect(find.text('已开启深色主题'), findsOneWidget);
      expect(find.text('当前为浅色主题'), findsNothing);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('Android back returns from secondary pages instead of exiting', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;

    final controller = AppController()
      ..settings = AppSettings()
      ..profiles = [
        Profile(
          id: 'p_test',
          name: 'Starter',
          rawYaml: starterRawYaml,
          updatedAt: DateTime(2026, 1, 1),
        ),
      ]
      ..activeProfileId = 'p_test'
      ..loaded = true;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildCxTheme(dark: false),
        home: AppScope(
          controller: controller,
          child: Material(
            type: MaterialType.transparency,
            child: const MobileShell(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    controller.setTab('connections');
    await tester.pump();
    expect(find.text('活跃连接'), findsWidgets);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(controller.activeTab, 'tools');

    controller.setTab('logs');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(controller.activeTab, 'tools');

    controller.openEditor(controller.profiles.first.id);
    await tester.pump();
    expect(controller.editingProfileId, isNotNull);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(controller.editingProfileId, isNull);
    expect(controller.activeTab, 'profiles');

    controller.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    debugDefaultTargetPlatformOverride = null;
  });

  for (final tab in ['logs', 'connections', 'proxies']) {
    testWidgets(
      '$tab stays usable with a landscape keyboard, and discards late edits on exit',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(840, 400)
          ..viewPadding = const FakeViewPadding(top: 24, bottom: 24)
          ..padding = const FakeViewPadding(top: 24)
          ..viewInsets = const FakeViewPadding(bottom: 260);
        final c = AppController()
          ..loaded = true
          ..activeTab = tab;
        addTearDown(c.dispose);
        if (tab == 'proxies') {
          c.profiles = [
            Profile(
              id: 'p',
              name: 'Test',
              rawYaml: starterRawYaml,
              updatedAt: DateTime(2026),
            ),
          ];
          c.activeGroup = 'Default';
          c.proxyGroups = [
            ProxyGroup(
              name: 'Default',
              type: 'Selector',
              now: 'Example',
              all: ['Example'],
              nodes: [ProxyEntry(name: 'Example', type: 'Vless')],
            ),
          ];
        }
        c.logs.addSystem('log message');
        c.connections.accept({
          'connections': [
            {
              'id': '1',
              'metadata': {'host': 'example.test', 'process': 'browser'},
            },
          ],
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildCxTheme(dark: false),
            home: AppScope(controller: c, child: const MobileShell()),
          ),
        );
        await tester.pumpAndSettle();
        final tooltip = switch (tab) {
          'logs' => '搜索日志',
          'connections' => '搜索连接',
          _ => '搜索节点',
        };
        await tester.tap(find.byTooltip(tooltip));
        await tester.pumpAndSettle();
        if (tab == 'proxies') {
          expect(
            tester.getSize(find.byType(ListView)).height,
            greaterThanOrEqualTo(66),
          );
          expect(find.text('Example').hitTestable(), findsOneWidget);
          expect(find.byTooltip('一键测速'), findsNothing);
        } else {
          expect(tester.getSize(find.byType(ListView)).height, greaterThan(20));
        }
        if (tab == 'logs') {
          final message = find.text('log message');
          expect(message.hitTestable(), findsOneWidget);
          final text = tester.getRect(message);
          expect(
            text.top,
            greaterThanOrEqualTo(tester.getTopLeft(find.byType(ListView)).dy),
          );
          expect(text.bottom, lessThanOrEqualTo(400 - 260));
        }
        final field = find.byType(TextField);
        await tester.enterText(field, 'e');
        await tester.pumpAndSettle();
        final input = tester.widget<TextField>(field).onChanged!;
        c.setTab(tab == 'logs' ? 'connections' : 'logs');
        await tester.pump();
        input('late');
        await tester.pumpAndSettle();
        expect(c.mobileSearchOpen, isFalse);
        expect(c.logs.search, isEmpty);
        expect(c.connections.search, isEmpty);
        expect(c.proxySearch, isEmpty);
        expect(field, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Empty profile list shows empty states', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;

    final controller = AppController()
      ..settings = AppSettings()
      ..profiles = []
      ..activeProfileId = ''
      ..loaded = true;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildCxTheme(dark: false),
        home: AppScope(
          controller: controller,
          child: Material(
            type: MaterialType.transparency,
            child: const MobileShell(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('暂无配置'), findsOneWidget);

    controller.setTab('proxies');
    await tester.pump();
    expect(find.text('暂无节点'), findsOneWidget);
    expect(find.text('请先添加订阅链接或本地配置文件'), findsOneWidget);
    expect(find.text('添加配置'), findsOneWidget);

    controller.setTab('profiles');
    await tester.pump();
    expect(find.text('还没有配置文件'), findsOneWidget);
    expect(find.text('导入订阅链接或本地文件即可开始使用'), findsOneWidget);

    controller.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Per-app list scrolls under fixed mode tabs and rounded card', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;

    final controller = AppController()
      ..settings = AppSettings(perAppProxy: true, perAppMode: 'whitelist')
      ..profiles = []
      ..activeProfileId = ''
      ..loaded = true
      ..appsLoaded = true
      ..installedApps = List.generate(
        80,
        (i) => InstalledApp(name: 'App $i', packageName: 'com.example.app$i'),
      );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildCxTheme(dark: false),
        home: AppScope(
          controller: controller,
          child: Material(
            type: MaterialType.transparency,
            child: const MobileShell(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    controller.setTab('perapp');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('白名单'), findsOneWidget);
    expect(find.byType(ListView), findsOneWidget);
    final tabBefore = tester.getTopLeft(find.text('全部应用'));
    final listRect = tester.getRect(find.byType(ListView));
    expect(listRect.bottom, lessThan(844 - 48));

    await tester.drag(find.byType(ListView), const Offset(0, -420));
    await tester.pump();
    expect(tester.getTopLeft(find.text('全部应用')), tabBefore);
    expect(find.textContaining('App 0'), findsNothing);
    expect(find.textContaining('App '), findsWidgets);
    expect(tester.takeException(), isNull);

    controller.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Mobile profile more menu is an anchored dropdown', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;

    final controller = AppController()
      ..settings = AppSettings()
      ..profiles = [
        Profile(
          id: 'p_test',
          name: '示例订阅',
          url: 'https://example.invalid/sub',
          rawYaml: starterRawYaml,
          updatedAt: DateTime(2026, 1, 1),
        ),
      ]
      ..activeProfileId = 'p_test'
      ..loaded = true
      ..activeTab = 'profiles';

    await tester.pumpWidget(
      MaterialApp(
        theme: buildCxTheme(dark: false),
        home: AppScope(
          controller: controller,
          child: Material(
            type: MaterialType.transparency,
            child: const MobileShell(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    final moreButton = find.byTooltip('更多操作');
    expect(moreButton, findsOneWidget);
    await tester.tap(moreButton);
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('预览'), findsOneWidget);
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('更新订阅'), findsNothing);
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('取消'), findsNothing);

    final menu = tester.getRect(
      find
          .ancestor(of: find.text('编辑'), matching: find.byType(Container))
          .first,
    );
    final buttonRect = tester.getRect(moreButton);
    expect(menu.width, inInclusiveRange(190, 192));
    expect(menu.top, greaterThanOrEqualTo(buttonRect.bottom - 1));
    expect((menu.right - (buttonRect.right + 3)).abs(), lessThan(2));

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(controller.editingProfileId, isNull);
    expect(find.text('编辑配置'), findsOneWidget);
    expect(find.text('订阅地址'), findsOneWidget);
    expect(find.text('配置文件'), findsOneWidget);
    expect(find.text('上传'), findsOneWidget);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(controller.editingProfileId, 'p_test');
    expect(find.text('编辑配置'), findsNothing);
    expect(find.text(starterRawYaml), findsOneWidget);

    controller.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    debugDefaultTargetPlatformOverride = null;
  });
}
