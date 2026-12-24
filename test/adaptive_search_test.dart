import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';
import 'support/mobile_shell.dart';

const _tablet = Size(1080, 800);
const _phone = Size(390, 800);

Profile _profile() => Profile(
  id: 'p',
  name: 'Test',
  rawYaml: 'rules: []',
  updatedAt: DateTime(2026),
);

Future<void> _open(WidgetTester tester, AppController c) async {
  addTearDown(tester.view.reset);
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = _tablet;
  await pumpMobileShell(tester, c);
  await tester.pumpAndSettle();
}

void main() {
  for (final tab in ['proxies', 'connections', 'logs']) {
    testWidgets('Android $tab keeps an editable filter across layout changes', (
      tester,
    ) async {
      final c =
          AppController(target: CoreTarget.android, storage: MemoryStore())
            ..activeTab = tab
            ..profiles = [_profile()];
      final field = find.byType(TextField);
      await _open(tester, c);
      var notifications = 0;
      c.addListener(() => notifications++);
      await tester.enterText(field, 'tablet');
      await tester.pumpAndSettle();
      expect(notifications, 0);
      expect(c.hasSearchText, isTrue);
      final beforeBack = tester.widget<TextField>(field).onChanged!;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      beforeBack('late');
      expect(c.hasSearchText, isFalse);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(notifications, 0);
      await tester.enterText(field, 'tablet');
      await tester.pumpAndSettle();
      final beforeResize = tester.widget<TextField>(field).onChanged!;
      tester.view.physicalSize = _phone;
      await tester.pumpAndSettle();
      beforeResize('late');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'tablet');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      c.toggleMobileSearch();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      await tester.enterText(field, 'phone');
      tester.view.physicalSize = _tablet;
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'phone');
      await tester.enterText(field, 'tablet again');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'tablet again');
      await tester.enterText(field, '');
      tester.view.physicalSize = _phone;
      await tester.pumpAndSettle();
      expect(field, findsNothing);

      tester.view.physicalSize = _tablet;
      await tester.pumpAndSettle();
      final staleInput = tester.widget<TextField>(field).onChanged!;
      c.setTab(tab == 'logs' ? 'connections' : 'logs');
      staleInput('late');
      expect(c.mobileSearchOpen, isFalse);
      expect(c.proxySearch, isEmpty);
      expect(c.connections.search, isEmpty);
      expect(c.logs.search, isEmpty);
    });
  }

  testWidgets(
    'tablet per-app Back clears a filter before returning to Control',
    (tester) async {
      final c =
          AppController(target: CoreTarget.android, storage: MemoryStore())
            ..activeTab = 'perapp'
            ..settings = AppSettings(perApp: PerAppRules(mode: 'whitelist'));
      await _open(tester, c);
      final field = find.byType(TextField);
      c.perApp.toggle('org.example.mail');
      await tester.enterText(field, 'example');
      await tester.pumpAndSettle();
      final beforeBack = tester.widget<TextField>(field).onChanged!;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      beforeBack('late');
      expect(c.activeTab, 'perapp');
      expect(c.perApp.search, isEmpty);
      expect(c.perApp.selected, {'org.example.mail'});
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.activeTab, 'control');
      expect(c.perApp.selected, isEmpty);
    },
  );

  testWidgets(
    'per-app search stays visible and Back clears it before leaving',
    (tester) async {
      final c =
          AppController(target: CoreTarget.android, storage: MemoryStore())
            ..activeTab = 'perapp'
            ..settings = AppSettings(perApp: PerAppRules(mode: 'whitelist'));
      await _open(tester, c);
      final field = find.byType(TextField);
      var notifications = 0;
      c.addListener(() => notifications++);
      await tester.enterText(field, 'example');
      tester.view.physicalSize = _phone;
      await tester.pumpAndSettle();
      expect(c.mobileSearchOpen, isFalse);
      expect(find.text('取消'), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, 'example');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.activeTab, 'perapp');
      expect(c.perApp.search, isEmpty);
      expect(notifications, 0);
      await tester.enterText(field, 'example');
      await tester.pumpAndSettle();
      c.perApp.setMode('all');
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(c.hasSearchText, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.activeTab, 'tools');
      expect(c.searchListenable, isNull);
    },
  );

  for (final (action, leave) in <(String, void Function(AppController))>[
    ('setTab', (c) => c.setTab('control')),
    ('activeTab assignment', (c) => c.activeTab = 'tools'),
    ('opening the editor', (c) => c.openEditor('p')),
  ]) {
    test('$action clears per-app search and draft in one notification', () {
      final c =
          AppController(target: CoreTarget.android, storage: MemoryStore())
            ..activeTab = 'perapp'
            ..profiles = [_profile()]
            ..settings = AppSettings(perApp: PerAppRules(mode: 'whitelist'));
      addTearDown(c.dispose);
      c.perApp.toggle('org.example.mail');
      final input = c.searchInput(c.perApp.setSearch, mobile: false);
      input('example');
      final changes = <(String, bool)>[];
      c.perApp.addListener(
        () => changes.add((c.perApp.search, c.perApp.dirty)),
      );

      leave(c);
      expect(c.activeTab, isNot('perapp'));
      input('late');
      expect(changes, [('', false)]);
    });
  }

  test('leaving a clean per-app tab retires input without notifying', () {
    final c = AppController(target: CoreTarget.android, storage: MemoryStore())
      ..activeTab = 'perapp'
      ..settings = AppSettings(perApp: PerAppRules(mode: 'whitelist'));
    addTearDown(c.dispose);
    final input = c.searchInput(c.perApp.setSearch, mobile: false);
    var notifications = 0;
    c.perApp.addListener(() => notifications++);
    c.setTab('control');
    input('late');
    expect(c.perApp.search, isEmpty);
    expect(notifications, 0);
  });

  for (final target in [CoreTarget.desktop, CoreTarget.web]) {
    test('$target keeps its wide search when switching tabs', () {
      final c = AppController(target: target, storage: MemoryStore())
        ..activeTab = 'logs';
      addTearDown(c.dispose);
      c.searchInput(c.logs.setSearch, mobile: false)('keep');
      c.setTab('control');
      expect(c.logs.search, 'keep');
    });
  }
}
