import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/shells/desktop_shell.dart';
import 'package:clashx/ui/shells/web_shell.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/views/control_view.dart';
import 'package:clashx/ui/widgets/app_logo.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TrafficController extends AppController {
  @override
  bool get running => true;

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

  void updateSpeeds() {
    _down = 600 * 1024;
    _up = 12 * 1024 * 1024;
    notifyListeners();
  }
}

void main() {
  test('secondary text follows light and dark palettes', () {
    expect(CxColors.light.text2, const Color(0xFF334155));
    expect(CxColors.light.text3, const Color(0xFF5B6678));
    expect(CxColors.dark.text2, const Color(0xFFCBD5E1));
    expect(CxColors.dark.text3, const Color(0xFF8B9BB0));
  });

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
      await tester.ensureVisible(find.text('日志'));
      await tester.tap(find.text('日志'));
      await tester.pumpAndSettle();
      expect(c.activeTab, 'logs');
      expect(tester.takeException(), isNull);
    },
  );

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
          'android' => ControlView(controller: c, isMobile: true),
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
          for (final title in ['虚拟网卡', '系统代理', '出站模式']) {
            final style = tester.widget<Text>(find.text(title)).style!;
            expect(style.fontSize, 13);
            if (windows) {
              expect(style.fontFamily, 'Segoe UI');
              expect(style.fontFamilyFallback!.first, 'Microsoft YaHei UI');
            }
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
