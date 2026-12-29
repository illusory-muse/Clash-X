import 'package:clashx/app.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/widgets/app_logo.dart';
import 'package:clashx/ui/widgets/startup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';

class _GateController extends AppController {
  _GateController({CoreTarget target = CoreTarget.android})
    : super(target: target, storage: MemoryStore());

  bool coreRunning = false;
  bool coreLoading = true;
  bool autoLoad = true;
  String? coreFailure;
  int retries = 0;
  int initializes = 0;

  @override
  bool get running => coreRunning;

  @override
  bool get startupLoading => coreLoading;

  @override
  String? get coreError => coreFailure;

  @override
  Future<void> initialize() async {
    initializes++;
    if (autoLoad) {
      loaded = true;
      notifyListeners();
    }
  }

  @override
  Future<void> reconnect() async {
    retries++;
  }
}

Widget _host(Widget child, {bool dark = false}) => MaterialApp(
  theme: buildCxTheme(dark: dark),
  home: Material(child: child),
);

void main() {
  testWidgets('loading shows the bare logo, name and spinner row', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(880, 600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(StartupScreen(loading: true, onRetry: () {})),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(AppLogo), findsOneWidget);
    expect(tester.getSize(find.byType(AppLogo)), const Size(52, 52));
    expect(find.text('Clash-X'), findsOneWidget);
    expect(find.text('正在启动核心...'), findsOneWidget);
    expect(find.text('核心未启动'), findsNothing);
    expect(find.text('重新启动'), findsNothing);
    expect(find.text('内核未运行'), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading stays centred in dark mode on phone and desktop', (
    tester,
  ) async {
    for (final size in const [Size(390, 844), Size(1280, 800)]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        _host(StartupScreen(loading: true, onRetry: () {}), dark: true),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final logo = tester.getCenter(find.byType(AppLogo));
      expect(logo.dx, closeTo(size.width / 2, 0.5));
      expect(logo.dy, lessThan(size.height / 2));
    }
    tester.view.reset();
  });

  testWidgets(
    'desktop retry button keeps its 36px height at 860x580',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(860, 580);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(StartupScreen(loading: false, onRetry: () {})),
      );
      await tester.pump();
      final button = find.ancestor(
        of: find.text('重新启动'),
        matching: find.byType(Container),
      );
      expect(tester.getSize(button.first).height, 36);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('stopped state shows only the status and restart button', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    var retries = 0;
    await tester.pumpWidget(
      _host(StartupScreen(loading: false, onRetry: () => retries++)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(AppLogo), findsOneWidget);
    expect(tester.getSize(find.byType(AppLogo)), const Size(52, 52));
    expect(find.text('核心未启动'), findsOneWidget);
    expect(find.text('重新启动'), findsOneWidget);
    expect(find.text('找不到内核程序'), findsNothing);
    expect(find.text('退出 Clash-X'), findsNothing);
    expect(find.text('Clash-X'), findsNothing);
    await tester.tap(find.text('重新启动'));
    await tester.pump();
    expect(retries, 1);
  });

  testWidgets(
    'CxApp gates the workspace behind loading and stopped screens',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final controller = _GateController();
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(controller.initializes, 1);
      expect(find.text('正在启动核心...'), findsOneWidget);
      expect(find.byType(AdaptiveShell), findsNothing);
      final background = tester.widget<ColoredBox>(
        find.byKey(const ValueKey('startup-native-background')),
      );
      expect(background.color, const Color(0xFFF8FAFD));

      controller
        ..coreLoading = false
        ..coreFailure = '内核意外退出，正在自动重启…'
        ..notifyListeners();
      await tester.pump();
      expect(find.text('核心未启动'), findsOneWidget);
      expect(find.text('内核意外退出，正在自动重启…'), findsNothing);
      expect(find.byType(AdaptiveShell), findsNothing);
      controller.showToast('找不到内核程序 clashx-core，请先构建内核或重新安装 Clash-X');
      await tester.pump();
      expect(find.textContaining('找不到内核程序'), findsNothing);
      final stoppedBackground = tester.widget<ColoredBox>(
        find.byKey(const ValueKey('startup-native-background')),
      );
      expect(stoppedBackground.color, const Color(0xFFF8FAFD));
      await tester.tap(find.text('重新启动'));
      await tester.pump();
      expect(controller.retries, 1);

      controller.coreLoading = true;
      controller.notifyListeners();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('正在启动核心...'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'initialization failure offers retry without a workspace',
    (tester) async {
      final controller = _GateController()
        ..initializationError = '无法读取本地数据，请检查存储空间和访问权限后重试'
        ..coreLoading = false;
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(find.text('核心未启动'), findsOneWidget);
      expect(find.text('重新启动'), findsOneWidget);
      expect(find.text('无法读取本地数据，请检查存储空间和访问权限后重试'), findsNothing);
      expect(find.byType(AdaptiveShell), findsNothing);
      await tester.tap(find.text('重新启动'));
      await tester.pump();
      expect(controller.initializes, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  test('startup state flags are wired into the controller', () {
    final controller = AppController(
      target: CoreTarget.android,
      storage: MemoryStore(),
    );
    addTearDown(controller.dispose);
    expect(controller.showStartupScreen, isTrue);
    expect(controller.startupLoading, isTrue);
  });

  testWidgets(
    'web startup uses the coloured gradient backdrop',
    (tester) async {
      final controller = _GateController(target: CoreTarget.web)
        ..autoLoad = false;
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(find.text('正在启动核心...'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('startup-native-background')),
        findsNothing,
      );
      final backdrop = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('startup-web-background')),
      );
      final gradient =
          (backdrop.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(gradient.colors, const [
        Color(0xFFE2F4FF),
        Color(0xFFF1F6FE),
        Color(0xFFE8F8F0),
        Color(0xFFECE9FF),
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
