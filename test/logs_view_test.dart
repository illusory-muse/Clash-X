import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/features/log_store.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/views/control_view.dart' show AppScope;
import 'package:clashx/ui/views/logs_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

LogEntry _entry(int i) =>
    LogEntry(time: '19:00:${i % 60}', level: 'INFO', message: 'log message $i');

Future<AppController> _pumpLogs(
  WidgetTester tester,
  List<LogEntry> entries,
) async {
  tester.view.physicalSize = const Size(390, 844);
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
      theme: buildCxTheme(dark: false),
      home: AppScope(
        controller: controller,
        child: const Material(child: LogsView(isMobile: true)),
      ),
    ),
  );
  return controller;
}

void _expectAtBottom(WidgetTester tester, {bool scrollable = true}) {
  final list = tester.widget<ListView>(find.byType(ListView));
  final position = list.controller!.position;
  expect(position.maxScrollExtent, scrollable ? greaterThan(0) : equals(0));
  expect(position.pixels, position.maxScrollExtent);
}

void main() {
  testWidgets(
    'short logs start at the top and follow new entries on overflow',
    (tester) async {
      final c = await _pumpLogs(tester, List.generate(2, _entry));
      _expectAtBottom(tester, scrollable: false);
      final firstY = tester.getTopLeft(find.text('log message 0')).dy;
      final cardY = tester.getTopLeft(find.byType(GlassCard)).dy;
      expect(firstY - cardY, lessThan(80));

      c.logs.addAll([for (var i = 2; i < 60; i++) _entry(i)]);
      c.setLogFilter('all');
      await tester.pump();
      _expectAtBottom(tester);

      c.logs.add(_entry(60));
      c.setLogFilter('all');
      await tester.pump();
      _expectAtBottom(tester);
    },
  );

  testWidgets('long logs open directly at the bottom', (tester) async {
    await _pumpLogs(tester, List.generate(80, _entry));
    _expectAtBottom(tester);
  });

  testWidgets('filter switch re-anchors long list at bottom', (tester) async {
    final c = await _pumpLogs(tester, [
      ...List.generate(40, _entry),
      for (var i = 0; i < 2; i++)
        LogEntry(time: '19:01:$i', level: 'WARN', message: 'warn $i'),
    ]);
    _expectAtBottom(tester);

    c.setLogFilter('WARN');
    await tester.pump();
    _expectAtBottom(tester, scrollable: false);

    c.setLogFilter('all');
    await tester.pump();
    _expectAtBottom(tester);
  });

  testWidgets(
    'visible log rows retain their elements when the oldest entry expires',
    (tester) async {
      final store = LogStore();
      for (var i = 0; i < LogStore.maxEntries; i++) {
        store.add(_entry(i));
      }
      final c = await _pumpLogs(tester, store.entries);
      final row = find.byKey(ObjectKey(store.entries.last));
      final element = tester.element(row);

      store.add(_entry(LogStore.maxEntries));
      c.logs
        ..clear()
        ..addAll(store.entries);
      c.setLogFilter('all');
      await tester.pump();

      expect(tester.element(row), same(element));
      _expectAtBottom(tester);
    },
  );
}
