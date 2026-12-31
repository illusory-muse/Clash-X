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
  bool cancelVisible = false;
  bool retryVisible = false;
  String? failureDescription;
  int initializes = 0;
  int cancels = 0;
  int retries = 0;

  @override
  bool get canCancelConfig => cancelVisible;

  @override
  bool get canRetryStartup => retryVisible || super.canRetryStartup;

  @override
  String? get startupErrorDescription =>
      failureDescription ?? super.startupErrorDescription;

  @override
  Future<void> cancelConfig() async {
    cancels++;
    cancelVisible = false;
    notifyListeners();
  }

  @override
  Future<void> retryStartup() async {
    retries++;
    if (!loaded) await super.retryStartup();
    retryVisible = false;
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

void _setView(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('waiting screen shows the bare logo, name and spinner row', (
    tester,
  ) async {
    _setView(tester, const Size(880, 600));
    await tester.pumpWidget(_host(const StartupScreen()));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(AppLogo), findsOneWidget);
    expect(tester.getSize(find.byType(AppLogo)), const Size(52, 52));
    expect(find.text('Clash-X'), findsOneWidget);
    expect(find.text('等待核心启动...'), findsOneWidget);
    expect(find.text('当前配置无法启动'), findsNothing);
    expect(find.text('核心启动失败'), findsNothing);
    expect(find.text('取消当前配置'), findsNothing);
    expect(find.text('重试'), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  });

  testWidgets('config error screen offers cancel current config', (
    tester,
  ) async {
    _setView(tester, const Size(880, 600));
    var cancels = 0;
    await tester.pumpWidget(
      _host(
        StartupScreen(
          status: StartupScreenStatus.configError,
          onAction: () => cancels++,
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(AppLogo), findsOneWidget);
    expect(tester.getSize(find.byType(AppLogo)), const Size(52, 52));
    expect(find.text('当前配置无法启动'), findsOneWidget);
    expect(find.text('取消当前配置'), findsOneWidget);
    expect(find.text('Clash-X'), findsNothing);
    expect(find.text('等待核心启动...'), findsNothing);
    expect(find.text('重试'), findsNothing);
    final button = tester.getSize(find.byKey(const ValueKey('startup-action')));
    expect(button.height, 36);
    expect(button.width, greaterThanOrEqualTo(120));
    await tester.tap(find.text('取消当前配置'));
    await tester.pump();
    expect(cancels, 1);
  });

  testWidgets('failure screen shows description and retry action', (
    tester,
  ) async {
    _setView(tester, const Size(880, 600));
    var retries = 0;
    await tester.pumpWidget(
      _host(
        StartupScreen(
          status: StartupScreenStatus.failure,
          description: '端口 7890 已被占用，或配置文件存在错误。',
          onAction: () => retries++,
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('核心启动失败'), findsOneWidget);
    expect(find.text('端口 7890 已被占用，或配置文件存在错误。'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('Clash-X'), findsNothing);
    expect(find.text('等待核心启动...'), findsNothing);
    expect(find.text('取消当前配置'), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(retries, 1);
  });

  testWidgets(
    'phone error action uses the larger touch target',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          StartupScreen(
            status: StartupScreenStatus.configError,
            onAction: () {},
          ),
        ),
      );
      await tester.pump();
      final button = tester.getSize(
        find.byKey(const ValueKey('startup-action')),
      );
      expect(button.height, 42);
      expect(button.width, greaterThanOrEqualTo(168));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('startup states stay centred in dark mode on phone and desktop', (
    tester,
  ) async {
    for (final size in const [Size(390, 844), Size(1280, 800)]) {
      for (final status in StartupScreenStatus.values) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          _host(
            StartupScreen(
              status: status,
              description: '端口 7890 已被占用，或配置文件存在错误。',
              onAction: () {},
            ),
            dark: true,
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final logo = tester.getCenter(find.byType(AppLogo));
        expect(logo.dx, closeTo(size.width / 2, 0.5));
        expect(logo.dy, lessThan(size.height / 2));
      }
    }
    tester.view.reset();
  });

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
      expect(find.text('当前配置无法启动'), findsNothing);
      expect(find.text('核心启动失败'), findsNothing);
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
    'CxApp offers cancel current config for configuration failures',
    (tester) async {
      final controller = _GateController()..cancelVisible = true;
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(find.text('当前配置无法启动'), findsOneWidget);
      expect(find.text('取消当前配置'), findsOneWidget);
      await tester.tap(find.text('取消当前配置'));
      await tester.pump();
      expect(controller.cancels, 1);
      expect(find.text('取消当前配置'), findsNothing);
      expect(find.text('等待核心启动...'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'CxApp offers retry for non-configuration startup failures',
    (tester) async {
      final controller = _GateController()
        ..retryVisible = true
        ..failureDescription = '端口 7890 已被占用，或配置文件存在错误。';
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(find.text('核心启动失败'), findsOneWidget);
      expect(find.text('端口 7890 已被占用，或配置文件存在错误。'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(controller.retries, 1);
      expect(find.text('重试'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'initialization failure shows the retry state without a workspace',
    (tester) async {
      final controller = _GateController()
        ..autoLoad = false
        ..initializationError = '无法读取本地数据，请检查存储空间和访问权限后重试';
      await tester.pumpWidget(CxApp(createController: () => controller));
      await tester.pump();
      expect(find.text('核心启动失败'), findsOneWidget);
      expect(find.text('无法读取本地数据，请检查存储空间和访问权限后重试'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.byType(AdaptiveShell), findsNothing);
      await tester.tap(find.text('重试'));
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
    expect(controller.canCancelConfig, isFalse);
    expect(controller.canRetryStartup, isFalse);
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
