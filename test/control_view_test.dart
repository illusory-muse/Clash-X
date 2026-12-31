import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/shells/desktop_shell.dart';
import 'package:clashx/ui/shells/web_shell.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/views/control/control_view.dart';
import 'package:clashx/ui/widgets/app_logo.dart';
import 'package:clashx/ui/widgets/glass_card.dart';
import 'package:clashx/ui/widgets/segmented_controls.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

class _TrafficController extends AppController {
  _TrafficController({super.target});
  @override
  bool get running => true;

  @override
  String get coreVersion => _coreVersion;
  String _coreVersion = 'v1.19.35';

  void setCoreVersion(String version) {
    _coreVersion = version;
    notifyListeners();
  }

  @override
  int get downSpeed => _down;
  int _down = 1280 * 1024;

  @override
  int get upSpeed => _up;
  int _up = 192 * 1024;

  @override
  int get downTotal => 123 * 1024 * 1024 * 1024;
  @override
  int get upTotal => 35 * 1024 * 1024 * 1024;

  @override
  final ValueNotifier<int> traffic = ValueNotifier(0);

  void updateSpeeds() {
    _down = 600 * 1024;
    _up = 12 * 1024 * 1024;
    traffic.value++;
  }

  @override
  void dispose() {
    traffic.dispose();
    super.dispose();
  }
}

Future<void> _pumpHome(
  WidgetTester tester, {
  required bool mobile,
  required AppController controller,
}) async {
  debugDefaultTargetPlatformOverride = mobile
      ? TargetPlatform.android
      : TargetPlatform.linux;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(mobile ? 390 : 960, 760);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildCxTheme(dark: false).copyWith(
        platform: mobile ? TargetPlatform.android : TargetPlatform.linux,
      ),
      home: AppScope(
        controller: controller,
        child: Material(child: ControlView(isMobile: mobile)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('secondary text follows light and dark palettes', () {
    expect(CxColors.light.text2, const Color(0xFF334155));
    expect(CxColors.light.text3, const Color(0xFF5B6678));
    expect(CxColors.dark.text2, const Color(0xFFCBD5E1));
    expect(CxColors.dark.text3, const Color(0xFF8B9BB0));
  });

  for (final (target, mobile) in [
    (CoreTarget.desktop, false),
    (CoreTarget.web, false),
    (CoreTarget.web, true),
    (CoreTarget.android, true),
  ]) {
    testWidgets(
      '$target home (mobile: $mobile) only shows the VPN FAB on Android',
      (tester) async {
        final c = _TrafficController(target: target)..loaded = true;
        addTearDown(c.dispose);
        try {
          await _pumpHome(tester, mobile: mobile, controller: c);
          if (target == CoreTarget.android) {
            expect(find.byTooltip('连接 VPN').hitTestable(), findsOneWidget);
            expect(
              tester.getSize(find.byTooltip('连接 VPN')),
              const Size.square(48),
            );
          } else {
            expect(find.byIcon(LucideIcons.play), findsNothing);
            expect(find.byIcon(LucideIcons.power), findsNothing);
          }
          if (!mobile) {
            final switches = tester.widgetList<MacSwitch>(
              find.byType(MacSwitch),
            );
            expect(switches.map((s) => s.onChanged != null), [
              true,
              target == CoreTarget.desktop,
            ]);
          }
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

  testWidgets(
    'narrow Web window reflows navigation, speeds and traffic totals',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(380, 700);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final c = _TrafficController()..loaded = true;
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildCxTheme(dark: false),
          home: AppScope(
            controller: c,
            child: Material(child: WebShell(onOpenCommandPalette: () {})),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final label in [
        '控制',
        '节点',
        '配置',
        '连接',
        '日志',
        '↓ 下载',
        '↑ 上传',
        '158.00',
      ]) {
        expect(tester.getSize(find.text(label)).width, greaterThan(0));
      }
      final version = find.byKey(const ValueKey('web-mihomo-version'));
      expect(tester.widget<Text>(version).data, 'concord v1.19.35');
      final versionRect = tester.getRect(version);
      expect(versionRect.bottom, lessThanOrEqualTo(700));
      expect(versionRect.bottom, greaterThan(680));

      c.setCoreVersion('1.19.36');
      await tester.pump();
      expect(tester.widget<Text>(version).data, 'concord v1.19.36');

      c.setCoreVersion('');
      await tester.pump();
      expect(tester.widget<Text>(version).data, 'concord');

      c.setCoreVersion('1.19.36');
      await tester.pump();

      await tester.ensureVisible(find.text('日志'));
      await tester.tap(find.text('日志'));
      await tester.pumpAndSettle();
      expect(c.activeTab, 'logs');
      expect(tester.widget<Text>(version).data, 'concord v1.19.36');
      expect(tester.takeException(), isNull);
    },
  );

  for (final mobile in [true, false]) {
    testWidgets(
      '${mobile ? 'mobile' : 'desktop'} home keeps concise profile, LAN and traffic copy',
      (tester) async {
        final c = _TrafficController()
          ..loaded = true
          ..lanIp = '192.168.3.12'
          ..profiles = [
            Profile(
              id: 'p',
              name: 'Test',
              rawYaml: 'proxies:\n  - {name: A, type: direct}\nrules: []',
              updatedAt: DateTime.now(),
            ),
          ]
          ..activeProfileId = 'p';
        addTearDown(c.dispose);
        await _pumpHome(tester, mobile: mobile, controller: c);
        expect(find.text('192.168.3.12'), findsOneWidget);
        expect(find.text('局域网'), findsNothing);
        expect(find.textContaining('1 节点 · '), findsOneWidget);
        expect(find.textContaining('个节点'), findsNothing);
        expect(find.textContaining('更新于'), findsNothing);
        if (mobile) {
          expect(find.text('↓'), findsNothing);
          expect(find.text('↑'), findsNothing);
          expect(find.text('下载'), findsOneWidget);
          expect(find.text('上传'), findsOneWidget);
          final lanCard = find.ancestor(
            of: find.text('内网 IP'),
            matching: find.byType(GlassCard),
          );
          final lanRect = tester.getRect(lanCard);
          final labelRect = tester.getRect(find.text('内网 IP'));
          final valueRect = tester.getRect(find.text('192.168.3.12'));
          expect(lanRect.height, closeTo(72, 0.5));
          expect(valueRect.top - labelRect.bottom, closeTo(6, 0.5));
          expect(labelRect.top - lanRect.top, closeTo(15, 0.5));
          expect(lanRect.bottom - valueRect.bottom, closeTo(15, 0.5));
          final traffic = find.ancestor(
            of: find.text('本次流量'),
            matching: find.byType(GlassCard),
          );
          expect(tester.getRect(traffic).bottom, closeTo(lanRect.bottom, 0.5));
        } else {
          expect(find.text('↓ 下载'), findsOneWidget);
          expect(find.text('↑ 上传'), findsOneWidget);
          expect(find.text('按分流规则'), findsNothing);
          expect(find.text('全局代理'), findsNothing);
          expect(find.text('全部直连'), findsNothing);
        }
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final mobile in [true, false]) {
    testWidgets(
      '${mobile ? 'mobile' : 'desktop'} home empty profile uses the short copy',
      (tester) async {
        final c = _TrafficController()..loaded = true;
        addTearDown(c.dispose);
        await _pumpHome(tester, mobile: mobile, controller: c);
        expect(find.text('暂无配置'), findsOneWidget);
        expect(find.text('暂无配置文件'), findsNothing);
        expect(find.text('添加订阅或本地文件后启动'), findsNothing);
        expect(find.text('添加订阅链接或导入本地文件即可开始使用'), findsNothing);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final mobile in [true, false]) {
    testWidgets(
      '${mobile ? 'mobile' : 'desktop'} home keeps preserved profiles selectable',
      (tester) async {
        final c = _TrafficController()
          ..loaded = true
          ..profiles = [
            Profile(
              id: 'p',
              name: 'Preserved',
              rawYaml: 'rules: ["MATCH,DIRECT"]',
              updatedAt: DateTime.now(),
            ),
          ];
        addTearDown(c.dispose);
        await _pumpHome(tester, mobile: mobile, controller: c);
        expect(find.text('未选择配置'), findsOneWidget);
        expect(find.text('Preserved'), findsNothing);
        await tester.tap(find.text(mobile ? '选择' : '选择配置'));
        await tester.pump();
        expect(c.activeTab, 'profiles');
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final shell in ['windows', 'linux', 'web', 'android']) {
    testWidgets(
      '$shell uses the new type scale and replaces speed values immediately',
      (tester) async {
        final mobile = shell == 'android';
        final windows = shell == 'windows';
        debugDefaultTargetPlatformOverride = windows
            ? TargetPlatform.windows
            : mobile
            ? TargetPlatform.android
            : TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.devicePixelRatio = 1.25;
        tester.view.physicalSize = Size(mobile ? 390 : 960, 760) * 1.25;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final c = _TrafficController()..loaded = true;
        addTearDown(c.dispose);
        final body = switch (shell) {
          'web' => WebShell(onOpenCommandPalette: () {}),
          'android' => const ControlView(isMobile: true),
          _ => DesktopShell(
            style: windows ? DesktopStyle.windows : DesktopStyle.linux,
          ),
        };
        await tester.pumpWidget(
          MaterialApp(
            theme: buildCxTheme(dark: false),
            home: AppScope(
              controller: c,
              child: Material(child: body),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (!mobile) {
          final side = shell == 'web' ? 24.0 : 28.0;
          expect(tester.getSize(find.byType(AppLogo)), Size.square(side));
          expect(find.text('X'), findsNothing);
          expect(find.text('代理全部流量'), findsOneWidget);
          for (final title in ['虚拟网卡', '系统代理']) {
            final style = tester.widget<Text>(find.text(title)).style!;
            expect(style.fontSize, 12);
            if (windows) {
              expect(style.fontFamily, 'Segoe UI');
              expect(style.fontFamilyFallback!.first, 'Microsoft YaHei UI');
            }
          }
          final modeStyle = tester.widget<Text>(find.text('出站模式')).style!;
          expect(modeStyle.fontSize, 13);
          if (windows) {
            expect(modeStyle.fontFamily, 'Segoe UI');
            expect(modeStyle.fontFamilyFallback!.first, 'Microsoft YaHei UI');
          }
        }
        for (final mode in ['规则', '全局', '直连']) {
          expect(find.text(mode), findsOneWidget);
        }
        expect(find.text('拦截'), findsNothing);
        expect(find.text('192'), findsOneWidget);
        final speed = find.text('1.25');
        expect(speed, findsOneWidget);
        expect(
          tester.widget<Text>(speed).style!.fontFeatures,
          contains(const FontFeature.tabularFigures()),
        );
        final valueElement = tester.element(speed);
        c.updateSpeeds();
        await tester.pump();
        expect(speed, findsNothing);
        expect(find.text('192'), findsNothing);
        expect(tester.element(find.text('600')), same(valueElement));
        expect(find.text('12.00'), findsOneWidget);
        expect(find.text('KB/s'), findsOneWidget);
        expect(find.text('MB/s'), findsOneWidget);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }
}
