import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/shells/desktop_shell.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

class _HomeController extends AppController {
  @override
  bool get running => true;
  @override
  int get downSpeed => 716 * 1024;
  @override
  int get upSpeed => 353 * 1024;
  @override
  int get downTotal => 31 * 1024 * 1024 * 1024;
  @override
  int get upTotal => 2050 * 1024 * 1024;
  @override
  ExitIpInfo? get exitIpInfo =>
      ExitIpInfo(ip: '103.149.248.12', region: 'HK · Hong Kong');
}

void main() {
  testWidgets('desktop home matches the HTML card rhythm and typography', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(880, 604);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    try {
      final c = _HomeController()
        ..loaded = true
        ..lanIp = '192.168.3.12'
        ..settings = AppSettings(
          tunEnabled: true,
          proxyEnabled: true,
          mode: 'rule',
        )
        ..profiles = [
          Profile(
            id: 'p',
            name: 'Xin',
            url: 'https://example.invalid/sub',
            rawYaml: 'proxies: []\nrules: []',
            updatedAt: DateTime.now().subtract(const Duration(minutes: 42)),
          ),
        ]
        ..activeProfileId = 'p';
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildCxTheme(
            dark: false,
          ).copyWith(platform: TargetPlatform.windows),
          home: AppScope(
            controller: c,
            child: Material(
              child: const DesktopShell(style: DesktopStyle.windows),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      Rect text(String value) => tester.getRect(find.text(value).first);
      Rect card(String value) => tester.getRect(
        find
            .ancestor(of: find.text(value), matching: find.byType(GlassCard))
            .first,
      );
      Rect iconCircle(IconData icon) => tester.getRect(
        find
            .ancestor(
              of: find.byIcon(icon),
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );

      final hero = card('103.149.248.12');
      expect(hero.left, closeTo(92, 0.1));
      expect(hero.right, closeTo(860, 0.1));
      expect(hero.top, closeTo(44, 0.1));
      expect(hero.height, closeTo(146.5, 0.75));
      expect(text('103.149.248.12').top, closeTo(62, 0.1));
      expect(text('103.149.248.12').height, closeTo(24, 0.1));
      expect(text('HK · Hong Kong').top, closeTo(88, 0.1));
      expect(text('HK · Hong Kong').height, closeTo(16.5, 0.75));
      expect(text('↓ 下载').top, closeTo(61, 0.1));
      expect(text('↓ 下载').height, closeTo(16.5, 0.75));

      final tun = card('虚拟网卡');
      final sys = card('系统代理');
      final mode = card('出站模式');
      expect(tun.top, closeTo(hero.bottom + 14, 0.1));
      expect(tun.left, closeTo(92, 0.1));
      expect(tun.width, closeTo(246.67, 0.1));
      expect(tun.height, closeTo(112.5, 0.75));
      expect(sys.left, closeTo(tun.right + 14, 0.1));
      expect(sys.top, closeTo(tun.top, 0.1));
      expect(sys.width, closeTo(tun.width, 0.1));
      expect(sys.height, closeTo(tun.height, 0.1));
      expect(mode.left, closeTo(sys.right + 14, 0.1));
      expect(mode.right, closeTo(hero.right, 0.1));
      expect(mode.height, closeTo(tun.height, 0.1));

      for (final (icon, label, title) in [
        (LucideIcons.shieldCheck, '虚拟网卡', '代理全部流量'),
        (LucideIcons.laptop, '系统代理', '127.0.0.1:7890'),
      ]) {
        final circle = iconCircle(icon);
        final titleRect = text(label);
        final detailRect = text(title);
        expect(circle.width, 36);
        expect(circle.height, 36);
        expect(titleRect.top - circle.bottom, closeTo(12, 0.1));
        expect(titleRect.height, closeTo(16, 0.1));
        expect(titleRect.left, closeTo(circle.left, 0.1));
        expect(
          tester.widget<Text>(find.text(label)).style!.fontSize,
          closeTo(12, 0.1),
        );
        expect(
          tester.widget<Text>(find.text(label)).style!.fontWeight,
          FontWeight.w600,
        );
        expect(detailRect.top - titleRect.bottom, closeTo(2, 0.1));
        expect(detailRect.height, closeTo(16.5, 0.75));
        expect(
          tester.widget<Text>(find.text(title)).style!.fontSize,
          closeTo(11, 0.1),
        );
      }
      final segmented = tester.getRect(find.byType(AppleSegmented<String>));
      expect(segmented.height, 36);
      expect(segmented.bottom, closeTo(mode.bottom - 15, 0.1));

      final profile = card('Xin');
      expect(profile.top, closeTo(tun.bottom + 14, 0.1));
      expect(profile.left, closeTo(hero.left, 0.1));
      expect(profile.width, closeTo(hero.width, 0.1));
      expect(profile.height, closeTo(64.5, 0.75));
      final profileName = text('Xin');
      final profileSubtitle = tester.getRect(
        find.textContaining('0 节点 · ').first,
      );
      expect(profileName.height, closeTo(16, 0.1));
      expect(profileSubtitle.top - profileName.bottom, closeTo(2, 0.1));
      expect(profileSubtitle.height, closeTo(16.5, 0.75));
      final update = tester.getRect(find.byType(SoftButton));
      expect(update.height, 28);
      expect(update.right, closeTo(profile.right - 15, 0.1));
      expect(update.center.dy, closeTo(profile.center.dy, 1));

      final traffic = card('本次流量');
      final active = card('活跃连接');
      final lan = card('内网 IP');
      expect(traffic.top, closeTo(profile.bottom + 14, 0.1));
      expect(traffic.left, closeTo(92, 0.1));
      expect(traffic.width, closeTo(246.67, 0.1));
      expect(traffic.height, closeTo(69.5, 0.1));
      expect(active.left, closeTo(traffic.right + 14, 0.1));
      expect(active.top, closeTo(traffic.top, 0.1));
      expect(active.height, closeTo(traffic.height, 0.1));
      expect(lan.left, closeTo(active.right + 14, 0.1));
      expect(lan.right, closeTo(hero.right, 0.1));
      expect(lan.height, closeTo(traffic.height, 0.1));
      for (final label in ['本次流量', '活跃连接', '内网 IP']) {
        final labelRect = text(label);
        final parent = label == '本次流量'
            ? traffic
            : label == '活跃连接'
            ? active
            : lan;
        expect(labelRect.height, closeTo(16.5, 0.75));
        expect(labelRect.top, closeTo(parent.top + 15, 0.75));
      }
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
