import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';
import 'support/mobile_shell.dart';

const _tablet = Size(1080, 800);
const _phone = Size(390, 800);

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
            ..profiles = [
              Profile(
                id: 'p',
                name: 'Test',
                rawYaml: 'rules: []',
                updatedAt: DateTime(2026),
              ),
            ];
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
            ..settings = AppSettings(
              perAppProxy: true,
              perAppMode: 'whitelist',
            );
      await _open(tester, c);
      final field = find.byType(TextField);
      await tester.enterText(field, 'example');
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.activeTab, 'perapp');
      expect(c.perApp.search, isEmpty);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.activeTab, 'control');
    },
  );

  testWidgets(
    'per-app search stays visible and Back clears it before leaving',
    (tester) async {
      final c =
          AppController(target: CoreTarget.android, storage: MemoryStore())
            ..activeTab = 'perapp'
            ..settings = AppSettings(
              perAppProxy: true,
              perAppMode: 'whitelist',
            );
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
      await c.perApp.setMode('all');
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(c.hasSearchText, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.activeTab, 'tools');
      expect(c.searchListenable, isNull);
    },
  );

  test('leaving the per-app tab retires its pending edits', () {
    final c = AppController(target: CoreTarget.android, storage: MemoryStore())
      ..activeTab = 'perapp'
      ..settings = AppSettings(perAppProxy: true, perAppMode: 'whitelist');
    addTearDown(c.dispose);
    final input = c.searchInput(c.perApp.setSearch, mobile: false);
    input('example');
    expect(c.hasSearchText, isTrue);
    c.setTab('control');
    input('late');
    expect(c.perApp.search, isEmpty);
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
