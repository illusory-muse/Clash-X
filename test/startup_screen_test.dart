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
  bool autoLoad = true;
  bool resetVisible = false;
  int initializes = 0;
  int resets = 0;

  @override
  bool get canResetConfig => resetVisible;

  @override
  Future<void> resetConfig() async {
    resets++;
    resetVisible = false;
    notifyListeners();
  }

  @override
  bool get running => coreRunning;

  @override
  Future<void> initialize() async {
    initializes++;
    if (autoLoad) {
      loaded = true;
      notifyListeners();
    }
  }
}

Widget _host(Widget child, {bool dark = false}) => MaterialApp(
  theme: buildCxTheme(dark: dark),
  home: Material(child: child),
);

void main() {
  testWidgets('waiting screen shows the bare logo, name and spinner row', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(880, 600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(const StartupScreen()));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(AppLogo), findsOneWidget);
    expect(tester.getSize(find.byType(AppLogo)), const Size(52, 52));
    expect(find.text('Clash-X'), findsOneWidget);
    expect(find.text('等待核心启动...'), findsOneWidget);
    expect(find.text('核心未启动'), findsNothing);
    expect(find.text('重新启动'), findsNothing);
    expect(find.text('内核未运行'), findsNothing);
    expect(find.text('重置配置'), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  });

  testWidgets('reset config action appears only when provided', (tester) async {
    var resets = 0;
    await tester.pumpWidget(
      _host(StartupScreen(onResetConfig: () => resets++)),
    );
    await tester.pump();
    expect(find.text('重置配置'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('startup-reset-config')));
    await tester.pump();
    expect(resets, 1);
  });

  testWidgets(
    'waiting screen stays centred in dark mode on phone and desktop',
    (tester) async {
      for (final size in const [Size(390, 844), Size(1280, 800)]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        await tester.pumpWidget(_host(const StartupScreen(), dark: true));
        await tester.pump();
        expect(tester.takeException(), isNull);
        final logo = tester.getCenter(find.byType(AppLogo));
        expect(logo.dx, closeTo(size.width / 2, 0.5));
        expect(logo.dy, lessThan(size.height / 2));
      }
      tester.view.reset();
    },
  );

  testWidgets(
    'CxApp gates the workspace behind the waiting screen',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final controller = _GateController();
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(controller.initializes, 1);
      expect(find.text('等待核心启动...'), findsOneWidget);
      expect(find.text('核心未启动'), findsNothing);
      expect(find.text('重新启动'), findsNothing);
      expect(find.byType(AdaptiveShell), findsNothing);
      final background = tester.widget<ColoredBox>(
        find.byKey(const ValueKey('startup-native-background')),
      );
      expect(background.color, const Color(0xFFF8FAFD));
      controller.showToast('找不到内核程序 clashx-core，请先构建内核或重新安装 Clash-X');
      await tester.pump();
      expect(find.textContaining('找不到内核程序'), findsNothing);
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('等待核心启动...'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'CxApp offers reset config when startup stops for manual recovery',
    (tester) async {
      final controller = _GateController()..resetVisible = true;
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(find.text('重置配置'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('startup-reset-config')));
      await tester.pump();
      expect(controller.resets, 1);
      expect(find.text('重置配置'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'initialization failure stays on the waiting screen without a workspace',
    (tester) async {
      final controller = _GateController()
        ..autoLoad = false
        ..initializationError = '无法读取本地数据，请检查存储空间和访问权限后重试';
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(find.text('等待核心启动...'), findsOneWidget);
      expect(find.text('无法读取本地数据，请检查存储空间和访问权限后重试'), findsNothing);
      expect(find.text('重新启动'), findsNothing);
      expect(find.byType(AdaptiveShell), findsNothing);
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
  });

  testWidgets(
    'web startup uses the coloured gradient backdrop',
    (tester) async {
      final controller = _GateController(target: CoreTarget.web)
        ..autoLoad = false;
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(find.text('等待核心启动...'), findsOneWidget);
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
