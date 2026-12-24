import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/ui/views/profiles/profile_editor_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/mobile_shell.dart';
import 'support/starter_profile.dart';

void _setViewport(
  WidgetTester tester,
  double height, {
  double width = 392,
  double top = 0,
  double bottom = 24,
}) {
  addTearDown(tester.view.reset);
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, height)
    ..viewPadding = FakeViewPadding(top: top, bottom: bottom)
    ..padding = FakeViewPadding(top: top, bottom: bottom);
}

void _setKeyboardHeight(WidgetTester tester, double height) {
  final safe = tester.view.viewPadding;
  tester.view.padding = FakeViewPadding(
    top: safe.top,
    bottom: (safe.bottom - height).clamp(0.0, safe.bottom),
  );
  tester.view.viewInsets = FakeViewPadding(bottom: height);
}

void main() {
  for (final (size, keyboard, tablet) in [
    (const Size(392, 760), 300.0, false),
    (const Size(840, 400), 260.0, false),
    (const Size(900, 600), 340.0, true),
  ]) {
    for (final tab in ['connections', 'logs']) {
      testWidgets(
        '$tab search and navigation stay anchored with the keyboard at $size',
        (tester) async {
          _setViewport(
            tester,
            size.height,
            width: size.width,
            top: 24,
            bottom: 16,
          );
          final c = AppController()
            ..loaded = true
            ..activeTab = tab;
          final logs = tab == 'logs';
          final rows = List.generate(24, (i) => 'example$i.test');
          if (logs) {
            rows.forEach(c.logs.addSystem);
          } else {
            c.connections.accept({
              'connections': [
                for (final (i, host) in rows.indexed)
                  {
                    'id': host,
                    'metadata': {'host': host},
                    'start': DateTime(2026, 1, 24 - i).toIso8601String(),
                  },
              ],
            });
          }
          await pumpMobileShell(tester, c);
          await tester.pumpAndSettle();
          if (!tablet) {
            await tester.tap(find.byTooltip(logs ? '搜索日志' : '搜索连接'));
            await tester.pumpAndSettle();
          }
          final field = find.byType(TextField);
          await tester.enterText(field, 'example');
          await tester.pumpAndSettle();
          final anchors = [
            field,
            find.text(logs ? '警告' : '代理'),
            if (tablet) ...[
              find.byKey(ValueKey('rail-$tab')),
              find.byTooltip('切换为深色外观'),
            ] else
              find.byKey(const ValueKey('mobile-bottom-nav')),
          ];
          final before = anchors.map(tester.getRect).toList();
          for (final height in [keyboard / 2, keyboard, 0.0]) {
            _setKeyboardHeight(tester, height);
            await tester.pumpAndSettle();
            expect(anchors.map(tester.getRect), before, reason: 'IME: $height');
            // Logs follow the newest row. Connections scroll down to the oldest.
            if (!logs) {
              final top = tester.getTopLeft(find.byType(ListView));
              await tester.dragFrom(
                top + const Offset(20, 20),
                const Offset(0, -2400),
              );
              await tester.pumpAndSettle();
            }
            final last = find.text(rows.last);
            expect(last.hitTestable(), findsOneWidget);
            expect(
              tester.getBottomLeft(last).dy,
              lessThanOrEqualTo(size.height - height),
            );
            expect(tester.takeException(), isNull);
          }
        },
        variant: androidVariant,
      );
    }
  }

  testWidgets(
    'portrait keyboard does not push the test FAB above it and keeps the last node reachable',
    (tester) async {
      _setViewport(tester, 760);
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
            nodes: nodes,
          ),
        ];
      await pumpMobileShell(tester, c);
      await tester.pumpAndSettle();
      final fab = find.byTooltip('一键测速');
      final nav = find.byKey(const ValueKey('mobile-bottom-nav'));
      final before = tester.getRect(fab);
      final navBefore = tester.getRect(nav);
      final safeBottom =
          tester.view.physicalSize.height - tester.view.viewPadding.bottom;
      expect(navBefore.bottom, safeBottom - 12);
      expect(before.bottom, safeBottom - 84);
      await tester.tap(find.byTooltip('搜索节点'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextField));
      _setKeyboardHeight(tester, 300);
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
      _setKeyboardHeight(tester, 0);
      await tester.pumpAndSettle();
      expect(tester.getRect(fab), before);
      expect(tester.getRect(nav), navBefore);
    },
    variant: androidVariant,
  );

  testWidgets(
    'home FAB and tab bar stay anchored while keyboard opens and closes',
    (tester) async {
      _setViewport(tester, 740);
      final c = AppController()..loaded = true;
      await pumpMobileShell(tester, c);
      await tester.pumpAndSettle();
      final anchors = [
        find.byTooltip('连接 VPN'),
        find.byKey(const ValueKey('mobile-bottom-nav')),
        find.text('本次流量'),
      ];
      final before = anchors.map(tester.getRect).toList();
      expect(find.text('首页').hitTestable(), findsOneWidget);
      for (final height in [12.0, 150.0, 300.0, 150.0, 12.0, 0.0]) {
        _setKeyboardHeight(tester, height);
        await tester.pump(const Duration(milliseconds: 16));
        expect(anchors.map(tester.getRect), before, reason: 'IME: $height');
      }
      await tester.pumpAndSettle();
      expect(anchors.map(tester.getRect), before);
      expect(find.text('首页').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: androidVariant,
  );

  for (final (layout, height, top, bottom) in [
    ('short three-button', 712.0, 24.0, 0.0),
    ('tall status bar', 752.0, 60.0, 24.0),
  ]) {
    testWidgets(
      '$layout layout keeps the profile strip above the power FAB',
      (tester) async {
        _setViewport(tester, height, top: top, bottom: bottom);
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
        await pumpMobileShell(tester, c);
        await tester.pumpAndSettle();
        final card = tester.getRect(
          find.ancestor(of: find.text('Xin'), matching: find.byType(GlassCard)),
        );
        final fab = tester.getRect(find.byTooltip('连接 VPN'));
        expect(card.bottom, lessThanOrEqualTo(fab.top));
        expect(tester.takeException(), isNull);
      },
      variant: androidVariant,
    );
  }

  testWidgets(
    'editor shrinks above the keyboard while the save action stays visible',
    (tester) async {
      _setViewport(tester, 760, bottom: 0);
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
      await pumpMobileShell(tester, c);
      await tester.pumpAndSettle();
      expect(find.byType(ProfileEditorView), findsOneWidget);
      _setKeyboardHeight(tester, 300);
      await tester.pumpAndSettle();
      final save = tester.getRect(find.text('保存'));
      expect(save.bottom, lessThanOrEqualTo(760 - 300));
      final editor = tester.getRect(find.byType(TextField));
      expect(editor.bottom, lessThanOrEqualTo(760 - 300));
      expect(editor.height, greaterThan(60));
      expect(tester.takeException(), isNull);
      _setKeyboardHeight(tester, 0);
      await tester.pumpAndSettle();
    },
    variant: androidVariant,
  );
}
