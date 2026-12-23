import 'package:clashx/models/models.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/views/profiles/profile_cards.dart';
import 'package:clashx/ui/views/proxies/proxy_node_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('desktop node names offer the complete label before selection', (
    tester,
  ) async {
    const label = '香港线路-相同的长名称-只有最后一段不同-02';
    await tester.pumpWidget(
      MaterialApp(
        theme: buildCxTheme(dark: false),
        home: Scaffold(
          body: SizedBox(
            width: 220,
            child: ProxyNodeCard(
              node: ProxyEntry(name: label, type: 'Trojan'),
              mobile: false,
              selected: false,
              testing: false,
              onTap: () => fail('unexpected selection'),
            ),
          ),
        ),
      ),
    );
    expect(find.byTooltip(label), findsOneWidget);
  });

  for (final mobile in [true, false]) {
    testWidgets(
      '${mobile ? 'mobile' : 'desktop'} profile card uses the compact two-line layout',
      (tester) async {
        var selects = 0;
        var updates = 0;
        Future<void> mount({required bool subscription}) async {
          final profile = Profile(
            id: 'p',
            name: '订阅配置名称很长用于验证单行省略',
            url: subscription ? 'https://example.invalid/sub' : '',
            rawYaml: 'rules: []',
            updatedAt: DateTime.now().subtract(const Duration(minutes: 3)),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: buildCxTheme(dark: false).copyWith(
                platform: mobile
                    ? TargetPlatform.android
                    : TargetPlatform.linux,
              ),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: mobile ? 358 : 440,
                    child: ProfileCard(
                      mobile: mobile,
                      profile: profile,
                      active: true,
                      updating: false,
                      onSelect: () => selects++,
                      onUpdate: () => updates++,
                      onEdit: () {},
                      onPreview: () {},
                      onDelete: () {},
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
        }

        await mount(subscription: true);
        final card = find.byType(ProfileCard);
        final menu = find.byTooltip('更多操作');
        final name = find.text('订阅配置名称很长用于验证单行省略');
        final subtitle = find.text('3 分钟前');
        expect(name, findsOneWidget);
        expect(
          find.byTooltip('订阅配置名称很长用于验证单行省略'),
          mobile ? findsNothing : findsOneWidget,
        );
        expect(subtitle, findsOneWidget);
        expect(find.textContaining('节点'), findsNothing);
        expect(find.textContaining('更新于'), findsNothing);
        expect(
          find.descendant(of: card, matching: find.byTooltip('更新订阅')),
          findsNothing,
        );
        expect(tester.widget<Text>(name).style!.fontWeight, FontWeight.w600);
        expect(tester.widget<Text>(name).maxLines, 1);
        expect(tester.widget<Text>(name).overflow, TextOverflow.ellipsis);
        expect(tester.widget<Text>(subtitle).maxLines, 1);
        expect(tester.widget<Text>(subtitle).overflow, TextOverflow.ellipsis);

        final cardRect = tester.getRect(card);
        final nameRect = tester.getRect(name);
        final subtitleRect = tester.getRect(subtitle);
        final menuRect = tester.getRect(menu);
        expect(nameRect.left, closeTo(cardRect.left + 17, 0.1));
        expect(subtitleRect.left, closeTo(nameRect.left, 0.1));
        expect(subtitleRect.top, greaterThan(nameRect.bottom));
        expect(menuRect.width, 32);
        expect(menuRect.height, 32);
        expect(menuRect.right, closeTo(cardRect.right - 17, 0.1));
        expect(menuRect.center.dy, closeTo(cardRect.center.dy, 0.1));
        expect(subtitleRect.right, lessThan(menuRect.left));

        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(selects, 0);
        expect(find.text('编辑'), findsOneWidget);
        expect(find.text('预览'), findsOneWidget);
        expect(find.text('更新'), findsOneWidget);
        expect(find.text('删除'), findsOneWidget);
        await tester.tap(find.text('更新'));
        await tester.pumpAndSettle();
        expect(updates, 1);
        expect(selects, 0);

        await mount(subscription: false);
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('编辑'), findsOneWidget);
        expect(find.text('预览'), findsOneWidget);
        expect(find.text('删除'), findsOneWidget);
        expect(find.text('更新'), findsNothing);
      },
    );
  }
}
