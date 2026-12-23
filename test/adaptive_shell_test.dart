import 'package:clashx/app.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/shells/desktop_shell.dart';
import 'package:clashx/ui/shells/web_shell.dart';
import 'package:clashx/ui/shells/wide_content.dart';
import 'package:clashx/ui/shells/wide_shell.dart';
import 'package:clashx/ui/views/profiles/profile_editor_view.dart';
import 'package:clashx/ui/views/profiles/profiles_view.dart';
import 'package:clashx/ui/views/tools/per_app_view.dart';
import 'package:clashx/ui/views/tools/tools_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';
import 'support/mobile_shell.dart';

class _Controller extends AppController {
  _Controller(CoreTarget target)
    : super(target: target, storage: MemoryStore());

  @override
  bool running = true;

  @override
  bool get proxyMasterOn => isAndroid;

  void preview(String? shell) {
    previewShell = shell;
    notifyListeners();
  }
}

const _desktops = TargetPlatformVariant({
  TargetPlatform.windows,
  TargetPlatform.macOS,
  TargetPlatform.linux,
});
final _bottom = find.byKey(const ValueKey('mobile-bottom-nav'));
final _windowsIndicator = find.byKey(const ValueKey('windows-rail-indicator'));
Finder _rail(String page) => find.byKey(ValueKey('rail-$page'));

Future<_Controller> _open(
  WidgetTester tester,
  CoreTarget target,
  Size size,
) async {
  final c = _Controller(target)
    ..profiles = [
      Profile(
        id: 'sample',
        name: '示例',
        rawYaml: 'rules: []',
        updatedAt: DateTime(2026),
      ),
    ]
    ..activeProfileId = 'sample'
    ..loaded = true;
  addTearDown(c.dispose);
  addTearDown(tester.view.reset);
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  await tester.pumpWidget(
    CxMaterialApp(
      dark: false,
      home: AppScope(
        controller: c,
        child: const Material(child: AdaptiveShell()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return c;
}

Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size * tester.view.devicePixelRatio;
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull, reason: 'window $size');
}

void main() {
  testWidgets(
    'Android uses the current logical short side without navigating',
    (tester) async {
      final c = await _open(tester, CoreTarget.android, const Size(390, 844));
      await tester.tap(find.text('配置'));
      await tester.pumpAndSettle();
      expect(c.activeTab, 'profiles');
      final host = tester.state(find.byType(AdaptiveShell));
      var changes = 0;
      c.addListener(() => changes++);
      tester.view.devicePixelRatio = 2;
      for (final (size, wide) in [
        (const Size(840, 400), false),
        (const Size(599, 1024), false),
        (const Size(600, 1024), true),
        (const Size(800, 1280), true),
        (const Size(1280, 800), true),
        (const Size(840, 600), true),
        (const Size(1024, 599), false),
        (const Size(420, 800), false),
      ]) {
        await _resize(tester, size);
        expect(find.byType(WideShell), wide ? findsOneWidget : findsNothing);
        expect(_bottom, wide ? findsNothing : findsOneWidget);
        expect(
          tester.widget<ProfilesView>(find.byType(ProfilesView)).isMobile,
          !wide,
        );
        expect(tester.state(find.byType(AdaptiveShell)), same(host));
        expect(c.activeTab, 'profiles');
        expect(c.activeProfileId, 'sample');
      }
      expect(changes, 0);
    },
    variant: androidVariant,
  );

  testWidgets(
    'tablet keeps Android controls and all destinations above the system bars',
    (tester) async {
      final c = await _open(tester, CoreTarget.android, const Size(600, 600));
      tester.view
        ..viewPadding = const FakeViewPadding(top: 24, bottom: 24, left: 32)
        ..padding = const FakeViewPadding(top: 24, bottom: 24, left: 32);
      await tester.pumpAndSettle();
      expect(find.byType(DesktopShell), findsNothing);
      expect(_windowsIndicator, findsNothing);
      expect(find.byTooltip('关闭'), findsNothing);
      expect(find.text('断开 VPN'), findsOneWidget);
      expect(find.text('系统代理'), findsNothing);
      expect(find.text('虚拟网卡'), findsNothing);
      expect(tester.getTopLeft(find.byType(WideContent)).dx, 104);
      expect(tester.getBottomLeft(find.byType(WideContent)).dy, 576);
      for (final tab in [
        'proxies',
        'profiles',
        'connections',
        'logs',
        'perapp',
        'control',
      ]) {
        final item = _rail(tab);
        expect(tester.getSize(item).shortestSide, greaterThanOrEqualTo(48));
        await tester.tap(item);
        await tester.pumpAndSettle();
        expect(c.activeTab, tab);
        expect(tester.takeException(), isNull, reason: tab);
      }
    },
    variant: androidVariant,
  );

  testWidgets(
    'tablet grid keeps touch targets and dismisses the menu on Back',
    (tester) async {
      final c = await _open(tester, CoreTarget.android, const Size(800, 900));
      await tester.tap(_rail('profiles'));
      await tester.pumpAndSettle();
      final more = find.byTooltip('更多操作');
      expect(tester.getSize(more).shortestSide, greaterThanOrEqualTo(48));
      await tester.tap(more);
      await tester.pumpAndSettle();
      for (final label in ['编辑', '预览', '删除']) {
        final target = find
            .ancestor(
              of: find.text(label),
              matching: find.byType(GestureDetector),
            )
            .first;
        expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('删除'), findsNothing);
      expect(c.activeProfileId, 'sample');
      expect(c.activeTab, 'profiles');
    },
    variant: androidVariant,
  );

  testWidgets(
    'tools and per-app settings stay on screen across split screen and Back',
    (tester) async {
      const phone = Size(400, 800);
      const tablet = Size(1000, 800);
      final c = await _open(tester, CoreTarget.android, phone);
      await tester.tap(find.text('工具'));
      await tester.pumpAndSettle();
      await _resize(tester, tablet);
      expect(c.activeTab, 'tools');
      expect(find.byType(ToolsView), findsOneWidget);
      await tester.tap(_rail('perapp'));
      await tester.pumpAndSettle();
      expect(find.byType(PerAppView), findsOneWidget);
      expect(find.text('全部应用'), findsOneWidget);
      await _resize(tester, phone);
      expect(c.activeTab, 'perapp');
      expect(find.byType(PerAppView), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.activeTab, 'tools');
    },
    variant: androidVariant,
  );

  testWidgets(
    'keyboard reduces the tablet viewport without switching navigation',
    (tester) async {
      final c = await _open(tester, CoreTarget.android, const Size(900, 600));
      const native = MethodChannel('com.clashx/native');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(native, (call) async {
        expect(call.method, 'getInstalledApps');
        return [
          {'name': 'Demo', 'packageName': 'org.demo'},
        ];
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      c.settings.perAppProxy = true;
      tester.view
        ..padding = const FakeViewPadding(top: 24)
        ..viewPadding = const FakeViewPadding(top: 24);
      for (final tab in ['proxies', 'connections', 'logs', 'perapp']) {
        c.setTab(tab);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'example');
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await tester.pumpAndSettle();
        expect(_bottom, findsNothing);
        expect(tester.getBottomRight(find.byType(WideContent)).dy, 260);
        expect(find.text('example').hitTestable(), findsOneWidget);
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .focusNode
              .hasFocus,
          isTrue,
        );
        if (tab == 'perapp') {
          expect(find.text('无匹配应用').hitTestable(), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
      }
    },
    variant: androidVariant,
  );

  testWidgets(
    'one Android editor and discard dialog survive live resizing',
    (tester) async {
      const tablet = Size(1024, 720);
      const phone = Size(410, 820);
      final c = await _open(tester, CoreTarget.android, tablet);
      c.openEditor('sample');
      await tester.pumpAndSettle();
      final editor = tester.state(find.byType(ProfileEditorView));
      final field = find.byType(TextField);
      const draft = 'rules: []\n# draft';
      await tester.enterText(field, draft);
      const cursor = TextSelection.collapsed(offset: 5);
      tester.widget<TextField>(field).controller!.selection = cursor;
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await _resize(tester, phone);
      expect(tester.state(find.byType(ProfileEditorView)), same(editor));
      expect(tester.widget<TextField>(field).controller!.selection, cursor);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(tester.getBottomRight(field).dy, lessThanOrEqualTo(820 - 260));
      tester.view.resetViewInsets();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _resize(tester, tablet);
      expect(find.text('放弃修改'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(ProfileEditorView)), same(editor));
      expect(c.editorSession?.text, draft);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _resize(tester, phone);
      await tester.tap(find.text('放弃修改'));
      await tester.pumpAndSettle();
      expect(c.editorSession, isNull);
      expect(c.activeProfile.rawYaml, 'rules: []');
      expect(c.activeTab, 'profiles');
      expect(_bottom, findsOneWidget);
    },
    variant: androidVariant,
  );

  testWidgets(
    'desktop minimum window keeps the native frame and rail dimensions',
    (tester) async {
      await _open(tester, CoreTarget.desktop, const Size(860, 580));
      expect(find.byType(WideShell), findsOneWidget);
      expect(find.byTooltip('最小化'), findsOneWidget);
      expect(_rail('perapp'), findsNothing);
      expect(_bottom, findsNothing);

      final platform = Theme.of(tester.element(_rail('control'))).platform;
      final windows = platform == TargetPlatform.windows;
      final (top, buttonSize) = switch (platform) {
        TargetPlatform.windows => (24, const Size(46, 32)),
        TargetPlatform.linux => (36, const Size.square(20)),
        TargetPlatform.macOS => (0, const Size.square(10)),
        _ => throw StateError('Expected a desktop platform'),
      };
      final content = tester.getTopLeft(find.byType(WideContent));
      expect(content.dy, top);
      for (final label in ['最小化', '最大化 / 还原', '关闭']) {
        expect(tester.getSize(find.byTooltip(label)), buttonSize);
      }
      final width = content.dx;
      final margin = windows ? 6 : 8;
      expect(width, windows ? 72 : 74);
      double? previousY;
      for (final tab in [
        'control',
        'proxies',
        'profiles',
        'connections',
        'logs',
      ]) {
        final button = _rail(tab);
        final bounds = tester.getRect(button);
        final icon = find.descendant(of: button, matching: find.byType(Icon));
        expect(bounds.left, margin, reason: tab);
        expect(bounds.right, width - 1 - margin, reason: tab);
        expect(bounds.height, 56, reason: tab);
        expect(tester.getSize(icon), const Size.square(16), reason: tab);
        final y = bounds.center.dy;
        if (previousY != null) expect(y - previousY, 62, reason: tab);
        previousY = y;
      }
    },
    variant: _desktops,
  );

  testWidgets(
    'desktop rail keeps platform selection and neutral hover colors',
    (tester) async {
      final c = await _open(tester, CoreTarget.desktop, const Size(860, 580));
      final context = tester.element(_rail('logs'));
      final windows = Theme.of(context).platform == TargetPlatform.windows;
      final cx = context.cx;
      const hover = {WidgetState.hovered};
      ButtonStyle style(String page) =>
          tester.widget<TextButton>(_rail(page)).style!;
      void expectSelected(String page) {
        final selected = style(page);
        expect(
          selected.shape!.resolve({}),
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(windows ? 6 : 12),
          ),
        );
        for (final states in [<WidgetState>{}, hover]) {
          expect(
            selected.backgroundColor!.resolve(states),
            windows ? cx.glassSubtle : cx.accentSoft,
          );
          expect(
            selected.foregroundColor!.resolve(states),
            windows ? cx.text1 : cx.accent,
          );
        }
        if (!windows) {
          expect(_windowsIndicator, findsNothing);
          return;
        }
        expect(_windowsIndicator, findsOneWidget);
        final bar = tester.getRect(_windowsIndicator);
        expect(bar.size, const Size(3, 20));
        final mark = tester.widget<DecoratedBox>(_windowsIndicator);
        expect((mark.decoration as BoxDecoration).color, cx.accent);
        expect(bar.left, tester.getTopLeft(find.byType(WideShell)).dx);
        expect(bar.center.dy, tester.getCenter(_rail(page)).dy);
      }

      expectSelected('control');
      final logs = style('logs');
      expect(logs.backgroundColor!.resolve({}), Colors.transparent);
      expect(logs.foregroundColor!.resolve({}), cx.text2);
      expect(logs.foregroundColor!.resolve(hover), cx.text1);
      expect(logs.backgroundColor!.resolve(hover), cx.glassSubtle);
      await tester.tap(_rail('logs'));
      await tester.pumpAndSettle();
      expect(c.activeTab, 'logs');
      expectSelected('logs');
      expect(style('control').foregroundColor!.resolve({}), cx.text2);
    },
    variant: _desktops,
  );

  testWidgets(
    'Web keeps top navigation on small and large windows and respects the login gate',
    (tester) async {
      final c = await _open(tester, CoreTarget.web, const Size(1080, 800));
      for (final width in [1080.0, 600.0, 390.0]) {
        await _resize(tester, Size(width, 750));
        expect(find.byType(WebShell), findsOneWidget);
        expect(tester.getTopLeft(find.text('控制')).dy, lessThan(100));
        expect(find.text('分应用'), findsNothing);
        expect(find.byType(WideShell), findsNothing);
        expect(_bottom, findsNothing);
      }
      await _resize(tester, const Size(1080, 800));
      c.preview('mobile');
      await tester.pumpAndSettle();
      expect(_bottom, findsOneWidget);
      await tester.tap(find.text('工具'));
      await tester.pumpAndSettle();
      expect(find.text('分应用代理'), findsNothing);
      c.setTab('control');
      c.preview('windows');
      await tester.pumpAndSettle();
      expect(find.byType(DesktopShell), findsOneWidget);
      expect(_windowsIndicator, findsOneWidget);
      expect(_rail('perapp'), findsNothing);
      c.running = false;
      c.preview('mobile');
      await tester.pumpAndSettle();
      expect(find.byType(WebShell), findsOneWidget);
      expect(find.text('重新检测'), findsOneWidget);
      expect(_bottom, findsNothing);
    },
    variant: androidVariant,
  );
}
