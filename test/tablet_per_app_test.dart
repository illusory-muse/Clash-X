import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'support/memory_store.dart';
import 'support/mobile_shell.dart';

void main() {
  for (final (label, mode) in [('白名单', 'whitelist'), ('黑名单', 'blacklist')]) {
    testWidgets(
      'tablet $mode keeps the selected app and package filter across rotation',
      (tester) async {
        const native = MethodChannel('com.clashx/native');
        final messenger = tester.binding.defaultBinaryMessenger;
        var loads = 0;
        messenger.setMockMethodCallHandler(native, (call) async {
          expect(call.method, 'getInstalledApps');
          loads++;
          return [
            for (var i = 0; i < 200; i++)
              {'name': 'App $i', 'packageName': 'org.example.p$i.app'},
          ];
        });
        addTearDown(() => messenger.setMockMethodCallHandler(native, null));
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(1024, 720);
        final c = AppController(
          target: CoreTarget.android,
          storage: MemoryStore(),
        )..setTab('perapp');
        await pumpMobileShell(tester, c);
        await tester.pumpAndSettle();

        Finder card(String text) => find.widgetWithText(GlassCard, text);
        Rect bounds(String text) => tester.getRect(card(text));
        final back = find.byTooltip('返回');
        final icon = find.descendant(
          of: back,
          matching: find.byIcon(LucideIcons.arrowLeft),
        );
        final caption = find.descendant(of: back, matching: find.text('返回'));
        final heading = find.text('分应用代理');
        final title = tester.getRect(heading);
        final button = find.widgetWithText(SoftButton, '返回');
        final style = tester.widget<Text>(heading).style!;
        expect(tester.getSize(back).height, greaterThanOrEqualTo(48));
        expect(tester.widget<SoftButton>(button).height, 32);
        expect(tester.widget<Icon>(icon).size, 14);
        expect(tester.widget<Text>(caption).style!.fontSize, 12);
        expect(style.fontSize, 14);
        expect(style.fontWeight, FontWeight.w600);
        expect(title.left - tester.getRect(button).right, 10);
        expect(
          tester.getRect(icon).right,
          lessThan(tester.getRect(caption).left),
        );
        expect(tester.getRect(caption).right, lessThan(title.left));
        expect(tester.getCenter(icon).dy, closeTo(title.center.dy, 1));
        expect(tester.getCenter(caption).dy, closeTo(title.center.dy, 1));

        final strip = find.byType(AppleSegmented<String>);
        final track = find
            .descendant(of: strip, matching: find.byType(DecoratedBox))
            .first;
        final modes = tester.getRect(track);
        expect(modes.size, const Size(280, 36));
        expect(modes.top, greaterThan(tester.getRect(back).bottom));
        expect(modes.left, lessThanOrEqualTo(title.left));
        final search = find.byType(TextField);
        expect(search, findsNothing);
        expect(find.text('开启 VPN 后，所有应用按当前出站模式分流。'), findsOneWidget);
        expect(loads, 0);

        // Touch targets extend above and below the visible 36 dp track.
        await tester.tapAt(
          tester.getCenter(find.text(label)) + const Offset(0, -23),
        );
        await tester.pumpAndSettle();
        expect(c.perApp.mode, mode);
        expect(tester.getRect(track), modes);
        final field = tester.getRect(search);
        expect(field.left, greaterThan(modes.right));
        expect(field.center.dy, closeTo(modes.center.dy, 1));
        expect(field.right, closeTo(bounds('App 2').right, 2));
        expect(field.width, lessThanOrEqualTo(modes.width));
        expect(find.textContaining('VPN'), findsNothing);
        expect(bounds('App 0').top, bounds('App 1').top);
        expect(bounds('App 1').top, bounds('App 2').top);
        expect(bounds('App 0').right, lessThan(bounds('App 1').left));
        expect(bounds('App 1').right, lessThan(bounds('App 2').left));
        expect(bounds('App 3').top, greaterThan(bounds('App 0').bottom));
        expect(find.text('App 199'), findsNothing);

        await tester.tap(card('App 1'));
        await tester.pumpAndSettle();
        expect(c.perApp.selected, {'org.example.p1.app'});
        expect(c.settings.perApp.mode, 'all');
        expect(c.perApp.dirty, isTrue);
        expect(tester.widget<GlassCard>(card('App 1')).active, isTrue);
        expect(find.textContaining('已选'), findsNothing);
        await tester.enterText(search, 'p1.app');
        await tester.pumpAndSettle();
        expect(find.text('App 0'), findsNothing);
        expect(card('App 1').hitTestable(), findsOneWidget);

        // Enter compact split screen, then return to the portrait tablet grid.
        for (final size in [const Size(390, 844), const Size(720, 1024)]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(tester.widget<TextField>(search).controller!.text, 'p1.app');
          expect(find.text('App 0'), findsNothing);
          expect(c.perApp.selected, {'org.example.p1.app'});
          expect(c.settings.perApp.mode, 'all');
          expect(find.text('保存').hitTestable(), findsOneWidget);
        }
        expect(tester.widget<GlassCard>(card('App 1')).active, isTrue);
        await tester.tap(card('App 1'));
        await tester.pumpAndSettle();
        expect(c.perApp.selected, isEmpty);

        await tester.enterText(search, 'missing');
        await tester.pumpAndSettle();
        expect(find.text('无匹配应用').hitTestable(), findsOneWidget);
        await tester.tapAt(
          tester.getCenter(find.text('全部应用')) + const Offset(0, 23),
        );
        await tester.pumpAndSettle();
        expect(c.perApp.mode, 'all');
        expect(c.perApp.dirty, isFalse);
        expect(c.perApp.search, isEmpty);
        expect(search, findsNothing);
        expect(find.text('无匹配应用'), findsNothing);
        expect(loads, 1);

        // The whole back button, including the space around its label, works.
        final point = mode == 'whitelist'
            ? tester.getCenter(icon)
            : tester.getCenter(caption) + const Offset(0, 23);
        await tester.tapAt(point);
        await tester.pumpAndSettle();
        expect(c.activeTab, 'control');
      },
      variant: androidVariant,
    );
  }

  testWidgets(
    'large text and the keyboard leave tablet search results reachable',
    (tester) async {
      const native = MethodChannel('com.clashx/native');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        native,
        (_) async => [
          {'name': 'Notes', 'packageName': 'org.example.notes'},
          {'name': 'Mail', 'packageName': 'org.example.mail'},
        ],
      );
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(600, 800);
      final c = AppController(
        target: CoreTarget.android,
        storage: MemoryStore(),
      )..setTab('perapp');
      await pumpMobileShell(tester, c);
      await tester.pumpAndSettle();
      await tester.tap(find.text('白名单'));
      await tester.pumpAndSettle();
      final modes = tester.getRect(find.byType(AppleSegmented<String>));
      final field = tester.getRect(find.byType(TextField));
      expect(field.top, greaterThanOrEqualTo(modes.bottom));
      expect(field.width, greaterThanOrEqualTo(modes.width));
      expect(
        tester.getTopLeft(find.text('Notes')).dy,
        tester.getTopLeft(find.text('Mail')).dy,
      );
      await tester.enterText(find.byType(TextField), 'mail');
      tester.view.viewInsets = const FakeViewPadding(bottom: 460);
      await tester.pumpAndSettle();
      expect(find.text('保存').hitTestable(), findsOneWidget);
      expect(find.text('Mail').hitTestable(), findsOneWidget);
      expect(find.text('Notes'), findsNothing);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
    variant: androidVariant,
  );
}
