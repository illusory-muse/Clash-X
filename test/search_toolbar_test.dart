import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/shells/wide_content.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'support/memory_store.dart';

void main() {
  for (final tab in ['proxies', 'connections', 'logs']) {
    testWidgets(
      '$tab search border, icons and action align before and after typing',
      (tester) async {
        final c =
            AppController(storage: MemoryStore(), target: CoreTarget.desktop)
              ..activeTab = tab
              ..profiles = [
                Profile(
                  id: 'p',
                  name: 'Test',
                  rawYaml: 'mode: rule',
                  updatedAt: DateTime(2026),
                ),
              ]
              ..activeProfileId = 'p'
              ..proxyGroups = [
                ProxyGroup(
                  name: 'Test',
                  type: 'Selector',
                  now: 'DIRECT',
                  nodes: [],
                ),
              ];
        addTearDown(c.dispose);
        addTearDown(tester.view.reset);
        final nodes = tab == 'proxies';
        for (final (width, dpr) in [(860.0, 2.0), (360.0, 1.25)]) {
          tester.view.devicePixelRatio = dpr;
          tester.view.physicalSize = Size(width * dpr, 600 * dpr);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildCxTheme(dark: width < 500),
              home: AppScope(
                controller: c,
                child: const Material(child: WideContent()),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final field = find.byType(TextField);
          expect(
            tester.widget<TextField>(field).decoration!.hintText,
            switch (tab) {
              'proxies' => '筛选节点',
              'connections' => '搜索域名或节点',
              _ => '搜索日志',
            },
          );
          final actionIcon = find.byIcon(
            nodes ? LucideIcons.arrowUpDown : LucideIcons.trash2,
          );
          final action = find
              .ancestor(
                of: actionIcon,
                matching: find.byType(AnimatedContainer),
              )
              .first;
          void check() {
            // A fixed outer TextField size does not imply a filled border of that size.
            final border = InputDecorator.containerOf(
              tester.element(find.byType(EditableText)),
            )!;
            final input = border.localToGlobal(Offset.zero) & border.size;
            final button = tester.getRect(action);
            expect(
              input.top,
              closeTo(button.top, 0.01),
              reason: '$input vs $button',
            );
            expect(
              input.bottom,
              closeTo(button.bottom, 0.01),
              reason: '$input vs $button',
            );
            if (width == 860) expect(input.top, 21);
            expect(input.height, 30);
            expect(input.width, nodes ? 160 : 192);
            expect(button.left - input.right, 8);
            if (nodes) expect(button.width, 36);
            for (final icon in [find.byIcon(LucideIcons.search), actionIcon]) {
              expect(tester.getCenter(icon).dy, closeTo(input.center.dy, 0.01));
            }
            expect(
              tester.getCenter(find.byType(EditableText)).dy,
              closeTo(input.center.dy, 0.6),
            );
            if (!nodes) {
              expect(
                tester.getCenter(find.text('清空')).dy,
                closeTo(input.center.dy, 0.01),
              );
            }
            expect(tester.takeException(), isNull);
          }

          check();
          await tester.tap(field);
          await tester.pumpAndSettle();
          check();
          await tester.enterText(field, '东京 example');
          await tester.pumpAndSettle();
          check();
          await tester.enterText(field, '');
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          check();
        }
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.linux,
        TargetPlatform.windows,
        TargetPlatform.macOS,
      }),
    );
  }
}
