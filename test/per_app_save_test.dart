import 'dart:async';

import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/ui/widgets/buttons.dart';
import 'package:flutter/material.dart' show Text, TextField;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';
import 'support/mobile_shell.dart';

class _DelayedStore extends MemoryStore {
  final firstWrite = Completer<void>();
  int writes = 0;

  @override
  Future<void> saveSettings(String snapshot) async {
    writes++;
    await firstWrite.future;
    await super.saveSettings(snapshot);
  }
}

void main() {
  for (final (device, size, parent) in [
    ('phone', const Size(390, 844), 'tools'),
    ('tablet', const Size(1024, 720), 'control'),
  ]) {
    testWidgets(
      '$device saves both per-app lists explicitly and discards unsaved changes on Back',
      (tester) async {
        const native = MethodChannel('com.clashx/native');
        const clock = 'org.example.clock';
        const notes = 'org.example.notes';
        const mail = 'org.example.mail';
        const maps = 'org.maps';
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(native, (call) async {
          expect(call.method, 'getInstalledApps');
          return [
            {'name': 'Clock', 'packageName': clock},
            {'name': 'Notes', 'packageName': notes},
            {'name': 'Mail', 'packageName': mail},
            {'name': 'Maps', 'packageName': maps},
          ];
        });
        addTearDown(() => messenger.setMockMethodCallHandler(native, null));
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = size;
        final store = _DelayedStore();
        final c = AppController(target: CoreTarget.android, storage: store);
        await pumpMobileShell(tester, c);
        await tester.pumpAndSettle();

        Future<void> tap(String text) async {
          await tester.tap(find.text(text));
          await tester.pumpAndSettle();
        }

        final save = find.text('保存');
        bool saveEnabled([String label = '保存']) => tester
            .widget<PrimaryButton>(find.widgetWithText(PrimaryButton, label))
            .enabled;
        Iterable<String?> packages() => tester
            .widgetList<Text>(find.textContaining('org.'))
            .map((text) => text.data);
        if (parent == 'tools') await tap('工具');
        await tap('分应用代理');
        expect(save.hitTestable(), findsOneWidget);
        expect(saveEnabled(), isTrue);
        final position = tester.getRect(save);
        await tap('保存');
        expect(c.toastNotifier.value?.message, '当前设置已保存');
        expect(store.writes, 0);
        await tap('白名单');
        expect(saveEnabled(), isTrue);
        expect(tester.getRect(save), position);
        await tap('全部应用');
        expect(saveEnabled(), isTrue);
        await tap('白名单');
        final title = tester.getCenter(find.text('分应用代理'));
        final button = tester.getCenter(save);
        expect(button.dx, greaterThan(size.width * 0.75));
        expect(button.dy, closeTo(title.dy, 2));
        expect(c.settings.perApp.mode, 'all');
        await tap('Notes');
        expect(packages(), [notes, clock, mail, maps]);
        await tap('黑名单');
        expect(c.perApp.selected, isEmpty);
        expect(packages(), [clock, notes, mail, maps]);
        await tap('Mail');
        expect(packages(), [mail, clock, notes, maps]);
        await tap('白名单');
        expect(c.perApp.selected, {notes});
        expect(packages(), [notes, clock, mail, maps]);
        await tester.pump(const Duration(seconds: 1));
        expect(c.settings.perApp.mode, 'all');
        expect(store.writes, 0);

        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(saveEnabled('保存中'), isFalse);
        await tester.tap(find.text('保存中'));
        store.firstWrite.complete();
        await tester.pumpAndSettle();
        expect(store.writes, 1);
        expect(c.activeTab, 'perapp');
        expect(saveEnabled(), isTrue);
        expect(tester.getRect(save), position);
        await tap('保存');
        expect(c.toastNotifier.value?.message, '当前设置已保存');
        expect(store.writes, 1);
        expect(c.settings.perApp.mode, 'whitelist');
        expect(c.settings.perApp.selected, {notes});
        final saved = store.settingsSnapshot;
        expect(saved, isNotNull);

        await tap('黑名单');
        expect(c.perApp.selected, {mail});
        await tester.enterText(find.byType(TextField), 'EXAMPLE');
        await tester.pumpAndSettle();
        expect(packages(), [mail, clock, notes]);
        // Selection order differs from the native list order.
        await tap('Notes');
        expect(c.perApp.selected, {notes, mail});
        expect(packages(), [notes, mail, clock]);
        await tap('Mail');
        expect(packages(), [notes, clock, mail]);
        // Header and system Back must both dismiss the filter before
        // leaving the picker and discarding either unsaved list.
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        expect(c.activeTab, 'perapp');
        expect(c.perApp.mode, 'blacklist');
        expect(c.perApp.selected, {notes});
        expect(c.perApp.search, isEmpty);
        expect(packages(), [notes, clock, mail, maps]);
        await tester.enterText(find.byType(TextField), 'EXAMPLE');
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(c.activeTab, 'perapp');
        expect(c.perApp.search, isEmpty);
        expect(c.perApp.selected, {notes});
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(c.activeTab, parent);
        expect(find.text('白名单 · 已选 1 个应用'), findsOneWidget);
        expect(store.settingsSnapshot, saved);

        await tap('分应用代理');
        expect(saveEnabled(), isTrue);
        expect(c.perApp.mode, 'whitelist');
        expect(c.perApp.selected, {notes});
        expect(packages(), [notes, clock, mail, maps]);
        await tap('黑名单');
        expect(c.perApp.selected, {mail});
        await tap('保存');
        expect(c.settings.perApp.mode, 'blacklist');
        expect(c.settings.perApp.selected, {mail});

        await tap('全部应用');
        expect(c.settings.perApp.mode, 'blacklist');
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        expect(c.activeTab, parent);
        expect(find.text('黑名单 · 已选 1 个应用'), findsOneWidget);
      },
      variant: androidVariant,
    );
  }
}
