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
import 'package:clashx/ui/widgets/app_logo.dart';
import 'package:clashx/ui/widgets/buttons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:re_editor/re_editor.dart';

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

void _expectEditorHeader(
  WidgetTester tester,
  String title, {
  required bool tablet,
}) {
  final back = find.widgetWithText(SoftButton, '返回');
  final button = tester.widget<SoftButton>(back);
  final icon = find.descendant(of: back, matching: find.byType(Icon));
  final heading = find.text(title);
  final style = tester.widget<Text>(heading).style!;
  expect(button.icon, LucideIcons.arrowLeft);
  expect(button.height, 32);
  expect(tester.widget<Icon>(icon).size, 14);
  expect(tester.widget<Text>(find.text('返回')).style!.fontSize, 12);
  expect(style.fontSize, 14);
  expect(style.fontWeight, FontWeight.w600);
  expect(tester.getRect(heading).left - tester.getRect(back).right, 10);
  expect(tester.getCenter(heading).dy, closeTo(tester.getCenter(back).dy, 1));
  if (tablet) {
    expect(
      tester.getSize(find.byTooltip('返回')).height,
      greaterThanOrEqualTo(48),
    );
    expect(find.byType(WideShell), findsNothing);
    expect(_bottom, findsNothing);
    expect(
      tester.getSize(find.byType(ProfileEditorView)).width,
      tester.getSize(find.byType(AdaptiveShell)).width,
    );
  }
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
        expect(
          tester.widget<Text>(find.text('示例')).style!.fontSize,
          wide ? 14 : 15,
        );
        expect(tester.state(find.byType(AdaptiveShell)), same(host));
        expect(c.activeTab, 'profiles');
        expect(c.activeProfileId, 'sample');
      }
      expect(changes, 0);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      await _resize(tester, const Size(600, 1024));
      final name = find.descendant(
        of: find.text('示例'),
        matching: find.byType(RichText),
      );
      expect(tester.widget<RichText>(name).textScaler.scale(14), 21);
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
      expect(_rail('perapp'), findsNothing);
      expect(tester.getTopLeft(find.byType(WideShell)), const Offset(32, 0));
      expect(tester.getBottomLeft(find.byType(WideShell)).dy, 600);
      expect(tester.getTopLeft(find.byType(AppLogo)).dy, 38);
      expect(
        tester.getTopLeft(find.byType(WideContent)),
        const Offset(104, 24),
      );
      expect(tester.getBottomLeft(find.byType(WideContent)).dy, 576);
      for (final tab in [
        'proxies',
        'profiles',
        'connections',
        'logs',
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
    'tablet panes extend under gesture and three-button bars in both themes',
    (tester) async {
      final c = await _open(tester, CoreTarget.android, const Size(1000, 800));
      final home = tester
          .widget<CxMaterialApp>(find.byType(CxMaterialApp))
          .home;
      for (final dark in [false, true]) {
        if (c.settings.darkMode != dark) c.toggleTheme();
        for (final inset in [16.0, 48.0]) {
          final bars = FakeViewPadding(top: 32, bottom: inset);
          tester.view
            ..viewPadding = bars
            ..padding = bars;
          await tester.pumpWidget(CxMaterialApp(dark: dark, home: home));
          await tester.pumpAndSettle();
          expect(
            tester.getRect(find.byType(WideShell)),
            const Rect.fromLTWH(0, 0, 1000, 800),
          );
          final content = tester.getRect(find.byType(WideContent));
          expect(content.top, 32);
          expect(content.bottom, 800 - inset);
          final themeButton = find.byTooltip(dark ? '切换为浅色外观' : '切换为深色外观');
          expect(tester.getBottomLeft(themeButton).dy, lessThan(800 - inset));
        }
        final style = SystemChrome.latestStyle!;
        expect(style.statusBarColor, Colors.transparent);
        expect(style.systemStatusBarContrastEnforced, isFalse);
        expect(
          style.statusBarIconBrightness,
          dark ? Brightness.light : Brightness.dark,
        );
        expect(style.systemNavigationBarColor, Colors.transparent);
        expect(style.systemNavigationBarDividerColor, Colors.transparent);
        expect(style.systemNavigationBarContrastEnforced, isFalse);
        expect(
          style.systemNavigationBarIconBrightness,
          style.statusBarIconBrightness,
        );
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
    'tablet subscription menu keeps Delete above the system navigation bar',
    (tester) async {
      final c = await _open(tester, CoreTarget.android, const Size(600, 600));
      const bars = FakeViewPadding(top: 24, bottom: 48);
      tester.view
        ..viewPadding = bars
        ..padding = bars;
      c.profiles = [
        ...c.profiles,
        for (var i = 0; i < 18; i++)
          Profile(
            id: 'p$i',
            name: '订阅$i',
            url: 'https://example.invalid/$i',
            rawYaml: 'rules: []',
            updatedAt: DateTime(2026),
          ),
      ];
      await tester.tap(_rail('profiles'));
      await tester.pumpAndSettle();
      // The menu fits below this button only if it overlaps the system bar.
      final more = find.byTooltip('更多操作').at(8);
      final scroll = Scrollable.of(tester.element(more)).position;
      scroll.jumpTo(scroll.pixels + tester.getCenter(more).dy - 355);
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
      final delete = find.widgetWithText(HoverRegion, '删除');
      expect(
        tester.getBottomLeft(delete).dy,
        lessThanOrEqualTo(600 - bars.bottom),
      );
    },
    variant: androidVariant,
  );

  testWidgets(
    'tablet opens per-app under Control and both back actions return there',
    (tester) async {
      final c = await _open(tester, CoreTarget.android, const Size(1000, 800));
      for (final systemBack in [false, true]) {
        await tester.tap(find.text('分应用代理'));
        await tester.pumpAndSettle();
        expect(c.activeTab, 'perapp');
        expect(find.byType(PerAppView), findsOneWidget);
        expect(_rail('perapp'), findsNothing);
        final control = tester.widget<TextButton>(_rail('control'));
        expect(
          control.style!.backgroundColor!.resolve({}),
          tester.element(_rail('control')).cx.accentSoft,
        );
        final back = find.byTooltip('返回');
        expect(tester.getSize(back).shortestSide, greaterThanOrEqualTo(48));
        if (systemBack) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(back);
        }
        await tester.pumpAndSettle();
        expect(c.activeTab, 'control');
        expect(find.byType(PerAppView), findsNothing);
      }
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
      expect(_rail('perapp'), findsNothing);
      await tester.tap(find.text('分应用代理'));
      await tester.pumpAndSettle();
      expect(find.byType(PerAppView), findsOneWidget);
      expect(find.text('全部应用'), findsOneWidget);
      await _resize(tester, phone);
      expect(c.activeTab, 'perapp');
      expect(find.byType(PerAppView), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.activeTab, 'tools');
      await tester.tap(find.text('分应用代理'));
      await tester.pumpAndSettle();
      await _resize(tester, tablet);
      expect(c.activeTab, 'perapp');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.activeTab, 'control');
    },
    variant: androidVariant,
  );

  testWidgets(
    'tablet keeps feed pages full height and resizes proxy pickers for the keyboard',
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
      c.settings.perApp = PerAppRules(mode: 'whitelist');
      const bars = FakeViewPadding(top: 24, bottom: 16);
      tester.view
        ..padding = bars
        ..viewPadding = bars;
      for (final tab in ['proxies', 'connections', 'logs', 'perapp']) {
        c.setTab(tab);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'example');
        tester.view
          ..padding = const FakeViewPadding(top: 24)
          ..viewInsets = const FakeViewPadding(bottom: 340);
        await tester.pumpAndSettle();
        expect(_bottom, findsNothing);
        expect(tester.getTopLeft(find.byType(WideContent)).dy, 24);
        final feed = tab == 'logs' || tab == 'connections';
        expect(
          tester.getBottomRight(find.byType(WideContent)).dy,
          feed ? 584 : 260,
        );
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
          expect(find.byTooltip('返回').hitTestable(), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        tester.view
          ..resetViewInsets()
          ..padding = bars;
        await tester.pumpAndSettle();
        expect(tester.getBottomRight(find.byType(WideContent)).dy, 584);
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
      tester.view
        ..viewPadding = const FakeViewPadding(top: 32)
        ..padding = const FakeViewPadding(top: 32);
      await tester.pumpAndSettle();
      c.openEditor('sample');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.getTopLeft(find.byType(WideShell)).dy, 0);
      expect(tester.getTopLeft(find.byType(WideContent)).dy, 32);
      expect(tester.getTopLeft(find.byType(ProfileEditorView)).dy, 32);
      await tester.pumpAndSettle();
      _expectEditorHeader(tester, '编辑 · 示例', tablet: true);
      final editor = tester.state(find.byType(ProfileEditorView));
      final field = find.byType(CodeEditor);
      const draft = 'rules: []\n# draft';
      await tester.tap(field);
      await tester.pump();
      final controller = tester.widget<CodeEditor>(field).controller!;
      controller.text = draft;
      const cursor = CodeLineSelection.collapsed(index: 0, offset: 5);
      controller.selection = cursor;
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await _resize(tester, phone);
      expect(tester.state(find.byType(ProfileEditorView)), same(editor));
      expect(find.text('返回'), findsNothing);
      expect(find.byTooltip('返回'), findsOneWidget);
      expect(tester.getTopLeft(find.byType(ProfileEditorView)).dy, 32);
      expect(controller.selection, cursor);
      expect(tester.widget<CodeEditor>(field).focusNode!.hasFocus, isTrue);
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
      _expectEditorHeader(tester, '编辑 · 示例', tablet: true);
      await tester.tapAt(
        tester.getCenter(find.byTooltip('返回')) + const Offset(0, 23),
      );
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

  for (final target in [CoreTarget.android, CoreTarget.desktop]) {
    testWidgets(
      '$target profile preview uses the desktop back button on wide screens',
      (tester) async {
        final tablet = target == CoreTarget.android;
        final c = await _open(tester, target, const Size(1024, 720));
        await tester.tap(_rail('profiles'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('预览'));
        await tester.pumpAndSettle();
        expect(c.editorSession?.readOnly, isTrue);
        _expectEditorHeader(tester, '预览 · 示例', tablet: tablet);
        if (tablet) {
          await tester.tapAt(
            tester.getCenter(find.byTooltip('返回')) + const Offset(0, -23),
          );
        } else {
          await tester.tap(find.text('返回'));
        }
        await tester.pumpAndSettle();
        expect(c.editorSession, isNull);
        expect(c.activeTab, 'profiles');
      },
      variant: target == CoreTarget.android ? androidVariant : _desktops,
    );
  }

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
    'Web keeps a single navigation row and respects the login gate',
    (tester) async {
      final c = await _open(tester, CoreTarget.web, const Size(1080, 800));
      for (final width in [1080.0, 1024.0, 600.0, 390.0]) {
        await _resize(tester, Size(width, 750));
        expect(find.byType(WebShell), findsOneWidget);
        final logoY = tester.getCenter(find.byType(AppLogo)).dy;
        for (final label in ['控制', '节点', '配置', '连接', '日志']) {
          expect(tester.getCenter(find.text(label)).dy, closeTo(logoY, 1));
          if (width >= 1024) {
            expect(find.text(label).hitTestable(), findsOneWidget);
          }
        }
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(WebShell), findsOneWidget);
      expect(find.text('等待核心启动...'), findsOneWidget);
      expect(_bottom, findsNothing);
    },
    variant: androidVariant,
  );

  testWidgets('Web keeps the profile grid in place during preview and edit', (
    tester,
  ) async {
    final c = await _open(tester, CoreTarget.web, const Size(1080, 720));
    c.profiles = [
      ...c.profiles,
      for (var i = 0; i < 30; i++)
        Profile(
          id: 'p$i',
          name: '示例$i',
          rawYaml: 'rules: []',
          updatedAt: DateTime(2026),
        ),
    ];
    c.setTab('profiles');
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('sample'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    double offset() => Scrollable.of(tester.element(card)).position.pixels;
    final initial = offset();
    expect(initial, greaterThan(0));

    for (final open in [c.previewProfile, c.openEditor]) {
      open('sample');
      await tester.pumpAndSettle();
      expect(find.byType(ProfileEditorView), findsOneWidget);
      expect(offset(), initial);
      expect(find.text('日志').hitTestable(), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ProfileEditorView), findsNothing);
      expect(offset(), initial);
      expect(find.text('日志').hitTestable(), findsOneWidget);
    }
  });

  testWidgets('Web command palette dismisses an open profile card menu', (
    tester,
  ) async {
    final c = await _open(tester, CoreTarget.web, const Size(1080, 720));
    c.setTab('profiles');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('预览').hitTestable(), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('预览'), findsNothing);
    await tester.enterText(find.byType(TextField), '预览');
    await tester.pumpAndSettle();
    await tester.tap(find.text('预览配置'));
    await tester.pumpAndSettle();
    expect(find.byType(ProfileEditorView), findsOneWidget);
    expect(find.text('预览'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ProfileEditorView), findsNothing);
    expect(find.byTooltip('更多操作').hitTestable(), findsOneWidget);
  });
}
