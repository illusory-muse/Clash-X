import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/shells/mobile_shell.dart';
import 'package:clashx/ui/views/control_view.dart' show AppScope;
import 'package:clashx/utils/format.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
            child: MobileShell(controller: controller),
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

  testWidgets('Empty profile list shows empty states and blocks core start', (
    tester,
  ) async {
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
            child: MobileShell(controller: controller),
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

    // With no profile, starting the core is refused and surfaces a hint.
    controller.setTab('control');
    await tester.pump();
    await controller.togglePower();
    await tester.pump();
    expect(controller.running, isFalse);
    expect(controller.toastNotifier.value?.message, '请先添加配置');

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
            child: MobileShell(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    controller.setTab('perapp');
    await tester.pump();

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
          name: 'Xin',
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
            child: MobileShell(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    final moreButton = find.byTooltip('更多操作');
    expect(moreButton, findsOneWidget);
    await tester.tap(moreButton);
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.text('编辑配置'), findsOneWidget);
    expect(find.text('追加配置'), findsOneWidget);
    expect(find.text('更新订阅'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('取消'), findsNothing);

    final menu = tester.getRect(
      find
          .ancestor(of: find.text('编辑配置'), matching: find.byType(Container))
          .first,
    );
    final buttonRect = tester.getRect(moreButton);
    expect(menu.width, inInclusiveRange(190, 192));
    expect(menu.top, greaterThanOrEqualTo(buttonRect.bottom - 1));
    expect((menu.right - (buttonRect.right + 3)).abs(), lessThan(2));

    await tester.tap(find.text('编辑配置'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(controller.editingProfileId, 'p_test');

    controller.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    debugDefaultTargetPlatformOverride = null;
  });
}
