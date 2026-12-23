import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/shells/command_palette.dart';
import 'package:clashx/ui/views/control/control_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';

class _Controller extends AppController {
  _Controller(CoreTarget target)
    : super(target: target, storage: MemoryStore());

  @override
  bool running = true;
  @override
  bool masterBusy = false;
  @override
  bool checkingExitIp = false;
  @override
  bool webSnapshotUnavailable = false;

  void publish() => notifyListeners();
}

Future<_Controller> _openPalette(
  WidgetTester tester, {
  CoreTarget target = CoreTarget.desktop,
}) async {
  final c = _Controller(target)
    ..loaded = true
    ..profiles = [
      Profile(
        id: 'p',
        name: '订阅',
        url: 'https://example.invalid/sub',
        rawYaml: 'rules: []',
        updatedAt: DateTime(2025),
      ),
    ]
    ..activeProfileId = 'p';
  addTearDown(c.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildCxTheme(dark: false),
      home: AppScope(
        controller: c,
        child: Material(child: ControlView(controller: c, isMobile: false)),
      ),
    ),
  );
  final host = tester.element(find.byType(ControlView));
  showGlassDialog<void>(
    context: host,
    controller: c,
    builder: (_) => CommandPaletteDialog(controller: c, hostContext: host),
  );
  await tester.pumpAndSettle();
  return c;
}

void main() {
  testWidgets(
    'busy switches disappear from the open palette and disable on home',
    (tester) async {
      final c = await _openPalette(tester);
      void check(bool enabled) {
        final switches = tester.widgetList<MacSwitch>(find.byType(MacSwitch));
        expect(switches.map((s) => s.onChanged != null), [enabled, enabled]);
        for (final label in ['开启 虚拟网卡 (TUN)', '开启 系统代理', c.powerAction]) {
          expect(find.text(label), enabled ? findsOneWidget : findsNothing);
        }
        expect(find.text('切换为全局模式'), findsOneWidget);
      }

      check(true);
      c
        ..masterBusy = true
        ..publish();
      await tester.pump();
      check(false);
      c
        ..masterBusy = false
        ..publish();
      await tester.pump();
      check(true);
    },
  );

  testWidgets('an in-flight probe and subscription update cannot be repeated', (
    tester,
  ) async {
    final c = await _openPalette(tester);
    final refresh = find.ancestor(
      of: find.byTooltip('重新检测出口'),
      matching: find.byType(HoverRegion),
    );
    expect(tester.widget<HoverRegion>(refresh).onTap, isNotNull);
    expect(find.text('检查出口 IP'), findsOneWidget);
    expect(find.text('更新当前订阅'), findsOneWidget);
    c.updatingProfiles.add('p');
    c
      ..checkingExitIp = true
      ..publish();
    await tester.pump();
    expect(tester.widget<HoverRegion>(refresh).onTap, isNull);
    final update = find.widgetWithText(SoftButton, '更新中');
    expect(tester.widget<SoftButton>(update).onTap, isNull);
    expect(find.text('检查出口 IP'), findsNothing);
    expect(find.text('更新当前订阅'), findsNothing);
  });

  testWidgets(
    'a stopped desktop can start but cannot probe or enable an OS proxy',
    (tester) async {
      final c = await _openPalette(tester);
      c
        ..running = false
        ..publish();
      await tester.pump();
      expect(find.text(c.powerAction), findsOneWidget);
      expect(find.text('开启 系统代理'), findsNothing);
      expect(find.text('检查出口 IP'), findsNothing);
    },
  );

  testWidgets('a Web snapshot loss blocks changes from the open palette', (
    tester,
  ) async {
    final c = await _openPalette(tester, target: CoreTarget.web);
    expect(find.text('开启 系统代理'), findsNothing);
    expect(find.text('切换为全局模式'), findsOneWidget);
    c
      ..webSnapshotUnavailable = true
      ..publish();
    await tester.pump();
    expect(find.text('开启 虚拟网卡 (TUN)'), findsNothing);
    expect(find.text('切换为全局模式'), findsNothing);
    expect(find.text('检查出口 IP'), findsNothing);
    expect(find.text('更新当前订阅'), findsNothing);
    expect(find.text('预览配置'), findsOneWidget);
  });
}
