import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/features/log_store.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/shells/mobile_shell.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/views/logs/logs_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

LogEntry _entry(int i) =>
    LogEntry(time: '19:00:${i % 60}', level: 'INFO', message: 'log message $i');

Future<AppController> _pumpLogs(
  WidgetTester tester,
  List<LogEntry> entries, {
  bool mobile = true,
}) async {
  tester.view.physicalSize = mobile
      ? const Size(390, 844)
      : const Size(960, 580);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final controller = AppController()
    ..settings = AppSettings()
    ..loaded = true
    ..activeTab = 'logs'
    ..logs.addAll(entries);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildCxTheme(dark: false).copyWith(
        platform: mobile ? TargetPlatform.android : TargetPlatform.linux,
      ),
      home: AppScope(
        controller: controller,
        child: Material(child: LogsView(isMobile: mobile)),
      ),
    ),
  );
  return controller;
}

void _expectAtBottom(
  WidgetTester tester,
  String latest, {
  bool scrollable = true,
}) {
  final finder = find.byType(ListView);
  final list = tester.widget<ListView>(finder);
  final position = list.controller!.position;
  final viewport = tester.getRect(finder);
  final lastRow = tester.getRect(find.text(latest));
  expect(viewport.contains(lastRow.center), isTrue);
  expect(viewport.bottom - lastRow.bottom, inInclusiveRange(0, 60));
  expect(position.maxScrollExtent, scrollable ? greaterThan(0) : equals(0));
  final bottom = position.axisDirection == AxisDirection.up
      ? position.minScrollExtent
      : position.maxScrollExtent;
  expect(position.pixels, bottom);
}

void main() {
  test(
    'kernel level takes precedence over message content; only last 800 survive',
    () {
      final store = LogStore();
      addTearDown(store.dispose);
      store.addAll(List.generate(1600, _entry));
      store.accept({
        'type': 'info',
        'payload': '[TCP] example.test match rule using A',
      });
      store.accept({'type': 'warning', 'payload': 'a --> b using DIRECT'});
      store.accept({'type': 'error', 'payload': 'timeout'});
      store.accept({'type': 'info', 'payload': null});
      expect(store.visible, hasLength(800));
      expect(store.visible.first.message, 'log message 803');
      expect(store.visible.skip(797).map((e) => e.level), [
        'INFO',
        'WARN',
        'ERROR',
      ]);
      store.setFilter('WARN');
      expect(store.visible.single.message, 'a --> b using DIRECT');
      store.setFilter('ERROR');
      expect(store.visible.single.message, 'timeout');
    },
  );

  testWidgets(
    'log bursts notify only the live feed, and clearing cancels pending updates',
    (tester) async {
      final c = AppController();
      addTearDown(c.dispose);
      int shell = 0, feed = 0;
      c.addListener(() => shell++);
      c.logs.addListener(() => feed++);
      c.logs.addAll(List.generate(900, _entry));
      expect(feed, 0);
      await tester.pump(LogStore.batchInterval);
      expect(feed, 1);
      expect(c.logs.visible, hasLength(800));
      c.logs.add(_entry(900));
      c.logs.clear();
      await tester.pump(LogStore.batchInterval);
      expect(c.logs.visible, isEmpty);
      expect(feed, 2);
      expect(shell, 0);
    },
  );

  for (final mobile in [true, false]) {
    testWidgets(
      'logs mobile=$mobile: independent levels, search and clear without pause',
      (tester) async {
        tester.view.physicalSize = Size(mobile ? 320 : 860, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final c = AppController()
          ..activeTab = 'logs'
          ..loaded = true;
        addTearDown(c.dispose);
        c.logs.addAll([
          LogEntry(
            level: 'INFO',
            time: '12:02:03',
            message: 'A match using DIRECT',
          ),
          LogEntry(level: 'WARN', time: '12:04:05', message: 'retry'),
          LogEntry(
            level: 'ERROR',
            time: '12:06:07',
            message: 'Api.Example.test',
          ),
        ]);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildCxTheme(dark: true),
            home: AppScope(
              controller: c,
              child: Material(
                child: mobile
                    ? const MobileShell()
                    : const LogsView(isMobile: false),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        for (final label in ['全部', '信息', '警告', '错误']) {
          expect(find.text(label), findsOneWidget);
        }
        expect(find.text('分流'), findsNothing);
        expect(find.byTooltip('暂停'), findsNothing);
        expect(find.text('暂停'), findsNothing);
        await tap(find.text('警告'));
        expect(find.text('retry'), findsOneWidget);
        expect(find.text('Api.Example.test'), findsNothing);
        await tap(find.text('错误'));
        expect(find.text('retry'), findsNothing);
        expect(find.text('Api.Example.test'), findsOneWidget);
        if (mobile) {
          expect(find.byType(TextField), findsNothing);
          await tap(find.byTooltip('搜索日志'));
        }
        final field = find.byType(TextField);
        expect(find.text(mobile ? '搜索日志关键字或域名' : '搜索日志'), findsOneWidget);
        await tester.enterText(field, '  EXAMPLE.test ');
        await tester.pumpAndSettle();
        expect(find.text('Api.Example.test'), findsOneWidget);
        await tester.enterText(field, 'retry');
        await tester.pumpAndSettle();
        expect(find.text('未找到匹配「retry」的日志'), findsOneWidget);
        await tap(find.text('全部'));
        await tester.enterText(field, '12:04');
        await tester.pumpAndSettle();
        expect(find.text('retry'), findsOneWidget);
        await tester.enterText(field, 'eRRoR');
        await tester.pumpAndSettle();
        expect(find.text('Api.Example.test'), findsOneWidget);
        expect(find.text('retry'), findsNothing);
        await tap(find.byTooltip('清除搜索'));
        expect(find.text('retry'), findsOneWidget);
        if (mobile) {
          await tester.enterText(field, 'match');
          await tester.pumpAndSettle();
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(c.logs.search, isEmpty);
          expect(field, findsNothing);
          expect(c.activeTab, 'logs');
        }
        await tap(mobile ? find.byTooltip('清空日志') : find.text('清空'));
        expect(find.text('暂无日志输出'), findsOneWidget);
        expect(c.logs.visible, isEmpty);
        c.logs.addSystem('fresh');
        await tester.pump(LogStore.batchInterval);
        expect(find.text('fresh'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'desktop log level column and message gaps use the compact rhythm',
    (tester) async {
      await _pumpLogs(tester, [_entry(17)], mobile: false);
      await tester.pump(LogStore.batchInterval);
      final time = tester.getRect(find.text('19:00:17'));
      final level = tester.getRect(find.text('INFO'));
      final message = tester.getRect(find.text('log message 17'));
      expect(level.width, closeTo(34.5, 0.01));
      expect(level.left - time.right, closeTo(8, 0.01));
      expect(message.left - level.right, closeTo(8, 0.01));
    },
  );

  testWidgets(
    'resizing to fit the entire log resumes following, including near the bottom',
    (tester) async {
      final c = await _pumpLogs(
        tester,
        List.generate(23, _entry),
        mobile: false,
      );
      final scroll = tester.widget<ListView>(find.byType(ListView)).controller!;
      scroll.jumpTo(90);
      await tester.pump();
      tester.view.physicalSize = const Size(960, 960);
      await tester.pumpAndSettle();
      expect(scroll.offset, 0);
      c.logs.addAll([for (var i = 23; i < 53; i++) _entry(i)]);
      await tester.pump(LogStore.batchInterval);
      _expectAtBottom(tester, 'log message 52');
      scroll.jumpTo(47);
      await tester.pump();
      c.logs.add(_entry(53));
      await tester.pump(LogStore.batchInterval);
      _expectAtBottom(tester, 'log message 53');
    },
  );

  testWidgets('an expired reading anchor is replaced on the next batch', (
    tester,
  ) async {
    final c = await _pumpLogs(tester, List.generate(800, _entry));
    final scroll = tester.widget<ListView>(find.byType(ListView)).controller!;
    scroll.jumpTo(340);
    await tester.pump();
    c.logs.addAll(List.generate(800, (i) => _entry(i + 800)));
    await tester.pump(LogStore.batchInterval);
    final anchor = find.text('log message 1590');
    final pos = tester.getTopLeft(anchor);
    c.logs.addAll(List.generate(3, (i) => _entry(i + 1600)));
    await tester.pump(LogStore.batchInterval);
    expect(tester.getTopLeft(anchor), pos);
  });

  testWidgets(
    'desktop copy preserves line boundaries and select all includes unmounted matches',
    (tester) async {
      final c = await _pumpLogs(
        tester,
        List.generate(800, _entry),
        mobile: false,
      );
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      Future<void> shortcut(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
      }

      c.logs.setSearch('message 7');
      await tester.pumpAndSettle();
      final message = tester.getRect(find.text('log message 797'));
      final single = await tester.startGesture(
        message.topLeft + const Offset(1, 6),
        kind: PointerDeviceKind.mouse,
      );
      await single.moveTo(message.centerRight - const Offset(1, 0));
      await tester.pump();
      await single.up();
      await tester.pump();
      await shortcut(LogicalKeyboardKey.keyC);
      expect(copied, 'log message 797');
      await tester.pump(const Duration(milliseconds: 500));
      final start =
          tester.getTopLeft(find.text('log message 795')) + const Offset(2, 6);
      final end = tester.getCenter(find.text('log message 798'));
      final pointer = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await pointer.moveTo(end);
      await tester.pump();
      await pointer.up();
      await tester.pump();
      await shortcut(LogicalKeyboardKey.keyC);
      expect(
        copied,
        contains('log message 796\n19:00:17 INFO log message 797'),
      );
      await shortcut(LogicalKeyboardKey.keyA);
      await shortcut(LogicalKeyboardKey.keyC);
      expect(
        copied,
        c.logs.visible
            .map((e) => '${e.time} ${e.level} ${e.message}')
            .join('\n'),
      );
      expect(copied!.split('\n'), hasLength(111));
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets('a log batch near the live edge does not cancel a slow drag', (
    tester,
  ) async {
    final c = await _pumpLogs(tester, List.generate(100, _entry));
    final list = find.byType(ListView);
    final scroll = tester.widget<ListView>(list).controller!;
    final drag = await tester.startGesture(tester.getCenter(list));
    await drag.moveBy(const Offset(0, 24));
    await drag.moveBy(const Offset(0, 16));
    await tester.pump();
    expect(scroll.offset, inInclusiveRange(1, 48));
    c.logs.add(_entry(100));
    await tester.pump(LogStore.batchInterval);
    await drag.moveBy(const Offset(0, 100));
    await tester.pump();
    expect(scroll.offset, greaterThan(48));
    await drag.up();
    await tester.pumpAndSettle();
  });

  testWidgets('scrolling up holds the reader in place while live logs arrive', (
    tester,
  ) async {
    final c = await _pumpLogs(tester, List.generate(800, _entry));
    final scroll = tester.widget<ListView>(find.byType(ListView)).controller!;
    scroll.jumpTo(340);
    await tester.pump();
    final anchor = find.text('log message 790');
    final before = tester.getTopLeft(anchor);
    c.logs.addAll(List.generate(140, (i) => _entry(i + 800)));
    await tester.pump(LogStore.batchInterval);
    expect(tester.getTopLeft(anchor), before);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    _expectAtBottom(tester, 'log message 939');
  });

  testWidgets(
    'short logs start at the top and follow new entries on overflow',
    (tester) async {
      final c = await _pumpLogs(tester, List.generate(2, _entry));
      _expectAtBottom(tester, 'log message 1', scrollable: false);
      final firstY = tester.getTopLeft(find.text('log message 0')).dy;
      final cardY = tester.getTopLeft(find.byType(GlassCard)).dy;
      expect(firstY - cardY, lessThan(80));
      expect(
        firstY,
        lessThan(tester.getTopLeft(find.text('log message 1')).dy),
      );

      c.logs.addAll([for (var i = 2; i < 60; i++) _entry(i)]);
      await tester.pump(LogStore.batchInterval);
      _expectAtBottom(tester, 'log message 59');

      c.logs.add(_entry(60));
      await tester.pump(LogStore.batchInterval);
      _expectAtBottom(tester, 'log message 60');
    },
  );

  testWidgets('desktop log scrollbar matches the code surface palette', (
    tester,
  ) async {
    await _pumpLogs(tester, List.generate(80, _entry), mobile: false);
    await tester.pump(LogStore.batchInterval);
    final scrollbar = find.byType(Scrollbar).first;
    final theme = ScrollbarTheme.of(tester.element(scrollbar));
    expect(theme.thickness?.resolve({}), 6);
    expect(theme.radius, const Radius.circular(999));
    expect(theme.thumbColor?.resolve({}), Colors.white.withValues(alpha: 0.22));
    expect(
      theme.thumbColor?.resolve({WidgetState.hovered}),
      Colors.white.withValues(alpha: 0.34),
    );
    expect(
      theme.thumbColor?.resolve({WidgetState.dragged}),
      Colors.white.withValues(alpha: 0.34),
    );
    expect(theme.trackColor?.resolve({}), Colors.transparent);
  });

  testWidgets('long logs open directly at the bottom', (tester) async {
    await _pumpLogs(tester, List.generate(80, _entry));
    _expectAtBottom(tester, 'log message 79');
    expect(find.text('log message 0'), findsNothing);
  });

  testWidgets('filter switch re-anchors long list at bottom', (tester) async {
    final c = await _pumpLogs(tester, [
      ...List.generate(40, _entry),
      for (var i = 0; i < 2; i++)
        LogEntry(time: '19:01:$i', level: 'WARN', message: 'warn $i'),
    ]);
    _expectAtBottom(tester, 'warn 1');
    c.logs.setFilter('WARN');
    await tester.pump();
    _expectAtBottom(tester, 'warn 1', scrollable: false);

    c.logs.setFilter('all');
    await tester.pump();
    _expectAtBottom(tester, 'warn 1');
  });

  testWidgets(
    'visible log rows retain their elements when the oldest entry expires',
    (tester) async {
      final c = await _pumpLogs(
        tester,
        List.generate(LogStore.maxEntries, _entry),
      );
      final row = find.byKey(ObjectKey(c.logs.visible.last));
      final element = tester.element(row);

      c.logs.add(_entry(LogStore.maxEntries));
      await tester.pump(LogStore.batchInterval);

      expect(tester.element(row), same(element));
      _expectAtBottom(tester, 'log message ${LogStore.maxEntries}');
    },
  );
}
