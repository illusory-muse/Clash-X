import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/views/logs_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:clashx/ui/views/control_view.dart' show AppScope;

LogEntry _entry(int i) => LogEntry(time: '19:00:$i', level: 'INFO', message: 'log message $i');

void main() {
  testWidgets('short logs stay top, long logs anchor bottom without jump', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    final c = AppController()
      ..settings = AppSettings()
      ..loaded = true
      ..activeTab = 'logs'
      ..logs.addAll(List.generate(2, _entry));
    await tester.pumpWidget(MaterialApp(
      theme: buildCxTheme(dark: false),
      home: AppScope(controller: c, child: Material(child: LogsView(isMobile: true))),
    ));
    await tester.pump();
    await tester.pump();
    var list = find.byType(ListView);
    var scrollable = find.descendant(of: list, matching: find.byType(Scrollable));
    var state = tester.state<ScrollableState>(scrollable);
    expect(state.position.maxScrollExtent, 0);
    expect(state.position.pixels, 0);

    final firstY = tester.getTopLeft(find.text('log message 0')).dy;
    final cardY = tester.getTopLeft(find.byType(GlassCard)).dy;
    expect(firstY - cardY, lessThan(80));

    for (var i = 2; i < 60; i++) {
      c.logs.add(_entry(i));
    }
    c.setLogFilter('all');
    await tester.pump();
    await tester.pump();
    list = find.byType(ListView);
    scrollable = find.descendant(of: list, matching: find.byType(Scrollable));
    state = tester.state<ScrollableState>(scrollable);
    expect(state.position.maxScrollExtent, greaterThan(0));
    expect(state.position.pixels, state.position.maxScrollExtent);

    c.logs.add(_entry(60));
    c.setLogFilter('all');
    await tester.pump();
    await tester.pump();
    list = find.byType(ListView);
    scrollable = find.descendant(of: list, matching: find.byType(Scrollable));
    state = tester.state<ScrollableState>(scrollable);
    expect(state.position.pixels, state.position.maxScrollExtent);

    c.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets('long logs open directly at the bottom', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    final c = AppController()
      ..settings = AppSettings()
      ..loaded = true
      ..activeTab = 'logs'
      ..logs.addAll(List.generate(80, _entry));
    await tester.pumpWidget(MaterialApp(
      theme: buildCxTheme(dark: false),
      home: AppScope(controller: c, child: Material(child: LogsView(isMobile: true))),
    ));
    await tester.pump();
    final scrollable = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    );
    final state = tester.state<ScrollableState>(scrollable);
    expect(state.position.maxScrollExtent, greaterThan(0));
    expect(state.position.pixels, state.position.maxScrollExtent);
    c.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}
