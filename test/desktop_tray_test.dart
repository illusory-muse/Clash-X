import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:clashx/app.dart';
import 'package:clashx/models/models.dart' show Profile;
import 'package:clashx/services/desktop_tray.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/ui/widgets/navigation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:re_editor/re_editor.dart';
import 'package:window_manager/window_manager.dart';

import 'support/memory_store.dart';

class _Storage extends MemoryStore {
  Completer<void>? writing;

  @override
  Future<void> saveSettings(String snapshot) async {
    await writing?.future;
    await super.saveSettings(snapshot);
  }
}

class _Controller extends AppController {
  _Controller(_Storage storage)
    : super(storage: storage, target: CoreTarget.desktop);

  int shutdowns = 0;
  Completer<void>? stopping;
  bool visible = true;

  @override
  bool get running => true;

  @override
  Future<void> initialize() async => loaded = true;

  @override
  void setForeground(bool foreground) => visible = foreground;

  @override
  Future<void> shutdown({bool fast = false}) async {
    shutdowns++;
    await stopping?.future;
  }
}

class _Tray extends Fake implements DesktopTrayService {
  bool available = true;
  int removals = 0;

  @override
  Future<bool> canHide() async => available;

  @override
  Future<void> destroy() async => removals++;
}

void main() {
  const desktop = TargetPlatformVariant({
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS,
  });
  const macOS = TargetPlatformVariant({TargetPlatform.macOS});
  late _Storage storage;
  late Size size;
  late _Controller controller;
  late _Tray tray;
  late List<String> methods;
  late Future<void> Function() show;
  Future<void> mount(
    WidgetTester tester, {
    Completer<DesktopTrayService?>? pending,
  }) async {
    size = const Size(1040, 720);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    storage = _Storage();
    controller = _Controller(storage);
    tray = _Tray();
    methods = [];
    const channel = MethodChannel('window_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    var visible = true;
    var minimized = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'isVisible') return visible;
      methods.add(call.method);
      if (call.method == 'isMinimized') return minimized;
      if (call.method == 'minimize') minimized = true;
      if (call.method == 'restore') minimized = false;
      if (call.method == 'hide') visible = false;
      if (call.method == 'show') visible = true;
      if (call.method == 'getBounds') {
        return <String, double>{
          'x': 0,
          'y': 0,
          'width': size.width,
          'height': size.height,
        };
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      CxApp(
        createController: () => controller,
        initTray: ({required onShow, required onQuit}) async {
          show = onShow;
          return pending == null ? tray : await pending.future;
        },
      ),
    );
    await tester.pumpAndSettle();
    methods.clear();
  }

  testWidgets(
    'caption close waits for tray readiness, hides once, and restores without quitting',
    (tester) async {
      final pending = Completer<DesktopTrayService?>();
      await mount(tester, pending: pending);
      final close =
          Theme.of(tester.element(find.byType(AdaptiveShell))).platform ==
              TargetPlatform.macOS
          ? find.byTooltip('关闭')
          : find.byIcon(LucideIcons.x);
      await tester.tap(close.first);
      await tester.pump();
      expect(methods, isEmpty);
      expect(controller.shutdowns, 0);
      pending.complete(tray);
      await tester.pumpAndSettle();
      expect(methods, ['hide']);
      expect(controller.visible, isFalse);
      expect(tray.removals, 0);
      await show();
      expect(methods, containsAllInOrder(['show', 'focus']));
      // A restored window can receive another WM_CLOSE before a focus callback.
      windowManager.listeners.single.onWindowClose();
      await tester.pump();
      expect(methods.where((m) => m == 'hide'), hasLength(2));
      await show();
      windowManager.listeners.single.onWindowFocus();
      expect(controller.visible, isTrue);
      expect(controller.shutdowns, 0);
    },
    variant: desktop,
  );

  testWidgets(
    'missing tray host minimizes instead of exiting or stranding the window',
    (tester) async {
      await mount(tester);
      tray.available = false;
      windowManager.listeners.single.onWindowClose();
      await tester.pump();
      expect(methods, ['minimize']);
      await show();
      expect(methods, ['minimize', 'isMinimized', 'restore', 'show', 'focus']);
      expect(controller.shutdowns, 0);
      expect(tray.removals, 0);
    },
    variant: desktop,
  );

  testWidgets(
    'Flutter close and plugin close coalesce; only macOS application quit cleans up',
    (tester) async {
      await mount(tester);
      final mac =
          Theme.of(tester.element(find.byType(AdaptiveShell))).platform ==
          TargetPlatform.macOS;
      if (!mac) windowManager.listeners.single.onWindowClose();
      expect(
        await tester.binding.handleRequestAppExit(),
        mac ? AppExitResponse.exit : AppExitResponse.cancel,
      );
      expect(controller.shutdowns, mac ? 1 : 0);
      expect(tray.removals, mac ? 1 : 0);
      expect(methods.where((m) => m == 'hide').length, mac ? 0 : 1);
    },
    variant: desktop,
  );

  testWidgets(
    'quit waits for a resize write even when the current size matches',
    (tester) async {
      await mount(tester);
      storage.writing = Completer();
      size = const Size(1200, 800);
      windowManager.listeners.single.onWindowResized();
      await tester.pump(const Duration(milliseconds: 350));
      expect(controller.settings.windowWidth, 1200);
      expect(storage.settingsSnapshot, isNull);

      final exit = tester.binding.handleRequestAppExit();
      await tester.pump(const Duration(milliseconds: 50));
      expect(controller.shutdowns, 0);
      storage.writing!.complete();
      expect(await exit, AppExitResponse.exit);
      expect(storage.settingsSnapshot, isNotNull);
      expect(controller.shutdowns, 1);
    },
    variant: macOS,
  );

  testWidgets('quit drains settings even if minimized bounds are invalid', (
    tester,
  ) async {
    await mount(tester);
    storage.writing = Completer();
    size = const Size(1200, 800);
    windowManager.listeners.single.onWindowResized();
    await tester.pump(const Duration(milliseconds: 350));
    size = Size.zero;
    final exit = tester.binding.handleRequestAppExit();
    await tester.pump();
    expect(controller.shutdowns, 0);
    storage.writing!.complete();
    expect(await exit, AppExitResponse.exit);
    expect(controller.settings.windowWidth, 1200);
    expect(storage.settingsSnapshot, isNotNull);
  }, variant: macOS);

  testWidgets('pending and final resize writes share one quit deadline', (
    tester,
  ) async {
    await mount(tester);
    final first = storage.writing = Completer<void>();
    size = const Size(1200, 800);
    windowManager.listeners.single.onWindowResize();
    await tester.pump(const Duration(milliseconds: 350));
    size = const Size(1300, 900);
    windowManager.listeners.single.onWindowResize();
    final exit = tester.binding.handleRequestAppExit();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    storage.writing = Completer();
    first.complete();
    await tester.pump(const Duration(milliseconds: 49));
    expect(controller.settings.windowWidth, 1300);
    expect(controller.shutdowns, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(controller.shutdowns, 1);
    expect(await exit, AppExitResponse.exit);
    storage.writing!.complete();
    await tester.pump(const Duration(milliseconds: 350));
    expect(methods.where((m) => m == 'getBounds'), hasLength(2));
  }, variant: macOS);

  testWidgets(
    'typing during the quit flush protects the draft and allows a later quit',
    (tester) async {
      await mount(tester);
      controller.profiles = [
        Profile(
          id: 'demo',
          name: 'Fixture',
          rawYaml: 'mode: rule',
          updatedAt: DateTime(2026),
        ),
      ];
      controller.activeProfileId = 'demo';
      controller.openEditor('demo');
      await tester.pumpAndSettle();
      final field = find.byType(CodeEditor);
      await tester.tap(field);
      await tester.pump(const Duration(milliseconds: 20));
      final editor = tester.widget<CodeEditor>(field).controller!;
      expect(controller.editorHasChanges, isFalse);

      size = const Size(1200, 800);
      storage.writing = Completer();
      final exit = tester.binding.handleRequestAppExit();
      await tester.pump();
      expect(controller.settings.windowWidth, 1200);
      expect(controller.shutdowns, 0);
      editor.text = 'mode: direct';
      await tester.pump();
      storage.writing!.complete();
      expect(await exit, AppExitResponse.cancel);
      expect(controller.editorSession!.text, 'mode: direct');
      expect(controller.shutdowns, 0);
      expect(tray.removals, 0);
      expect(methods, containsAllInOrder(['show', 'focus']));

      editor.text = 'mode: rule';
      await tester.pump();
      controller.editorSession!.saving = true;
      methods.clear();
      expect(
        await tester.binding.handleRequestAppExit(),
        AppExitResponse.cancel,
      );
      expect(methods, isNot(contains('getBounds')));
      expect(controller.shutdowns, 0);
      controller.editorSession!.saving = false;
      controller.stopping = Completer();
      final pendingExit = tester.binding.handleRequestAppExit();
      await tester.pump();
      await tester.pump();
      final focus = tester.widget<CodeEditor>(field).focusNode!;
      expect(focus.canRequestFocus, isFalse);
      expect(focus.hasFocus, isFalse);
      controller.stopping!.completeError(StateError('proxy restore failed'));
      expect(await pendingExit, AppExitResponse.cancel);
      await tester.pump();
      expect(focus.canRequestFocus, isTrue);
      controller.stopping = null;
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
      expect(controller.shutdowns, 2);
      expect(tray.removals, 1);
    },
    variant: macOS,
  );

  testWidgets('a close request is distinct from the explicit quit command', (
    tester,
  ) async {
    await mount(tester);
    const DesktopWindowRequest.close().dispatch(
      tester.element(find.byType(AdaptiveShell)),
    );
    await tester.pump();
    expect(controller.shutdowns, 0);
    expect(methods, ['hide']);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('退出 Clash-X'), findsOneWidget);
  }, variant: desktop);

  testWidgets(
    'a toast stays above the keyboard and keeps its text while fading',
    (tester) async {
      await mount(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      controller.showToast('配置未保存');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final message = find.text('配置未保存');
      expect(tester.getBottomLeft(message).dy, lessThan(720 - 260));
      await tester.pump(const Duration(milliseconds: 2000));
      expect(message, findsOneWidget);
      final opacity = tester.widget<AnimatedOpacity>(
        find
            .ancestor(of: message, matching: find.byType(AnimatedOpacity))
            .first,
      );
      expect(opacity.opacity, 0);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );
}
