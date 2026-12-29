import 'package:clashx/state/app_controller.dart';
import 'package:clashx/ui/views/profiles/profile_dialog.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/mobile_shell.dart';

void main() {
  for (final (tab, title) in [('profiles', '还没有配置文件'), ('proxies', '暂无节点')]) {
    for (final (size, cardWidth, scroll) in [
      (const Size(800, 360), 768.0, true),
      (const Size(390, 844), 358.0, false),
      (const Size(1024, 720), 912.0, false),
    ]) {
      testWidgets('empty $tab keeps Add reachable at $size', (tester) async {
        addTearDown(tester.view.reset);
        const safe = FakeViewPadding(top: 24, bottom: 16);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = size
          ..viewPadding = safe
          ..padding = safe;
        final c = AppController()
          ..activeTab = tab
          ..loaded = true;
        await pumpMobileShell(tester, c);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final card = find.widgetWithText(GlassCard, title);
        final add = find.widgetWithText(PrimaryButton, '添加配置');
        expect(tester.getSize(card).width, cardWidth);
        if (scroll) {
          await tester.drag(find.text(title), const Offset(0, -160));
          await tester.pumpAndSettle();
        }
        expect(add.hitTestable(), findsOneWidget);
        await tester.tap(add);
        await tester.pumpAndSettle();
        expect(find.byType(ProfileDialog), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, variant: androidVariant);
    }
  }

  testWidgets(
    'empty profiles and proxies cards share the wide layout',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1024, 720);
      Future<Size> measure(String tab, String title) async {
        final c = AppController()
          ..activeTab = tab
          ..loaded = true;
        await pumpMobileShell(tester, c);
        await tester.pumpAndSettle();
        return tester.getSize(find.widgetWithText(GlassCard, title));
      }

      final profiles = await measure('profiles', '还没有配置文件');
      final proxies = await measure('proxies', '暂无节点');
      expect(proxies, profiles);
      expect(profiles.width, 912);
    },
    variant: androidVariant,
  );
}
