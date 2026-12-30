import 'dart:async';

import 'package:clashx/app.dart';
import 'package:clashx/domain/runtime_config.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/models/profile_catalog.dart';
import 'package:clashx/services/profile_file_picker.dart';
import 'package:clashx/services/key_value_store.dart';
import 'package:clashx/services/subscription.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/shells/command_palette.dart';
import 'package:clashx/ui/shells/desktop_shell.dart';
import 'package:clashx/ui/shells/mobile_shell.dart';
import 'package:clashx/ui/shells/web_shell.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/views/profiles/profile_cards.dart';
import 'package:clashx/ui/views/profiles/profile_dialog.dart';
import 'package:clashx/ui/views/profiles/profile_editor_view.dart';
import 'package:clashx/ui/widgets/common.dart'
    show PrimaryButton, showGlassDialog;
import 'package:clashx/ui/widgets/glass_card.dart';
import 'package:clashx/ui/widgets/page_transitions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';

import 'support/memory_store.dart';

const _url = 'https://example.invalid/old?token=demo';
const _newUrl = 'https://example.invalid/new';
const _raw = 'rules: ["MATCH,DIRECT"]';
const _replacement = 'rules: ["MATCH,REJECT"]';

class _Downloads {
  final urls = <String>[];
  String? body = _replacement;

  Future<String> fetch(String url) async {
    urls.add(url);
    return body ?? (throw SubscriptionFetchException('订阅下载失败'));
  }
}

class _Controller extends AppController {
  _Controller(CoreTarget target, this.downloads)
    : super(
        target: target,
        storage: MemoryStore(),
        fetchSubscription: downloads.fetch,
      );

  final _Downloads downloads;
  String? file;
  bool failRead = false;
  int reloads = 0;
  int bulkUpdates = 0;
  Completer<void>? applying;

  @override
  Future<void> updateAllProfiles() async {
    bulkUpdates++;
  }

  bool connected = true;

  @override
  int get mixedPort => 7777;

  @override
  bool get running => connected;

  void disconnect() {
    connected = false;
    notifyListeners();
  }

  void seedWebProfiles() => installWebProfiles(
    ProfileCatalog(
      revision: '1',
      activeProfileId: activeProfileId,
      profiles: profiles,
    ),
  );

  @override
  Future<String> commitWebProfile(ProfileChange change, Profile? active) async {
    if (change.apply) await applyActiveProfile(active, ([publish]) async {});
    return '${int.parse(change.revision) + 1}';
  }

  @override
  Future<void> applyActiveProfile(Profile? active, ProfileCommit commit) async {
    reloads++;
    await applying?.future;
    await commit();
  }

  @override
  Future<PickedProfileFile?> pickProfileFile() async {
    if (failRead) throw const FormatException('文件不可读');
    final content = file;
    return content == null
        ? null
        : PickedProfileFile(name: 'test.yml', content: content);
  }
}

Future<_Controller> _mount(
  WidgetTester tester,
  CoreTarget target, {
  bool local = false,
  bool dark = false,
  double width = 390,
  List<Profile> extraProfiles = const [],
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = target == CoreTarget.android
      ? Size(width, 700)
      : const Size(1100, 720);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final c = _Controller(target, _Downloads())
    ..profiles = [
      Profile(
        id: 'test',
        name: '示例配置',
        url: local ? '' : _url,
        rawYaml: _raw,
        updatedAt: DateTime(2025),
      ),
      ...extraProfiles,
    ]
    ..activeProfileId = 'test'
    ..activeTab = 'profiles'
    ..loaded = true;
  if (target == CoreTarget.web) c.seedWebProfiles();
  addTearDown(c.dispose);
  await _showShell(tester, c, target, dark: dark);
  return c;
}

Future<void> _showShell(
  WidgetTester tester,
  AppController c,
  CoreTarget target, {
  bool dark = false,
}) async {
  final shell = switch (target) {
    CoreTarget.android => const MobileShell(),
    CoreTarget.desktop => const DesktopShell(style: DesktopStyle.windows),
    CoreTarget.web => WebShell(onOpenCommandPalette: () {}),
  };
  await tester.pumpWidget(
    CxMaterialApp(
      dark: dark,
      home: AppScope(
        controller: c,
        child: Material(child: shell),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openPalette(WidgetTester tester, AppController c) async {
  final host = tester.element(find.byType(DesktopShell));
  showGlassDialog<void>(
    context: host,
    controller: c,
    builder: (_) => CommandPaletteDialog(controller: c, hostContext: host),
  );
  await tester.pumpAndSettle();
}

Future<void> _paletteCommand(
  WidgetTester tester,
  AppController c,
  String name,
) async {
  await _openPalette(tester, c);
  await tester.enterText(find.byType(TextField).last, name);
  await tester.pumpAndSettle();
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
}

Future<void> _editFromPalette(WidgetTester tester, AppController c) async {
  await _openPalette(tester, c);
  await tester.enterText(find.byType(TextField).last, '编辑');
  await tester.pumpAndSettle();
  await _tap(tester, '编辑配置');
}

Future<void> _back(WidgetTester tester, CoreTarget target) async {
  switch (target) {
    case CoreTarget.android:
      await tester.binding.handlePopRoute();
    case CoreTarget.desktop:
      await tester.tap(find.text('返回'));
    case CoreTarget.web:
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  }
  await tester.pumpAndSettle();
}

Finder _profileMenu(String id) => find.descendant(
  of: find.byKey(ValueKey(id)),
  matching: find.byTooltip('更多操作'),
);

Future<void> _menu(WidgetTester tester, [String action = '编辑']) async {
  await tester.tap(_profileMenu('test'));
  await tester.pumpAndSettle();
  await _tap(tester, action);
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _tapDialog(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(of: find.byType(ProfileDialog), matching: find.text(label)),
  );
  await tester.pumpAndSettle();
}

bool _enabled(WidgetTester tester, [String label = '保存']) => tester
    .widget<PrimaryButton>(find.widgetWithText(PrimaryButton, label))
    .enabled;

Future<void> _enter(WidgetTester tester, Finder field, String text) async {
  await tester.enterText(field, text);
  await tester.pump();
}

CodeEditor _yamlWidget(WidgetTester tester) =>
    tester.widget<CodeEditor>(find.byType(CodeEditor));

CodeLineEditingController _yaml(WidgetTester tester) =>
    _yamlWidget(tester).controller!;

Future<void> _enterYaml(WidgetTester tester, String text) async {
  _yaml(tester).text = text;
  await tester.pump();
}

void main() {
  for (final add in [true, false]) {
    testWidgets('Android ${add ? 'add' : 'edit'} uses a regular URL keyboard', (
      tester,
    ) async {
      await _mount(tester, CoreTarget.android);
      if (add) {
        await tester.tap(find.byTooltip('添加配置'));
        await tester.pumpAndSettle();
      } else {
        await _menu(tester);
      }
      final fields = find.byType(TextField);
      expect(
        tester.widget<TextField>(fields.first).decoration!.hintText,
        add ? '选填' : '请输入配置名称',
      );
      expect(
        tester.widget<TextField>(fields.last).decoration!.hintText,
        '请输入订阅URL',
      );
      await tester.showKeyboard(fields.last);
      final args = tester.testTextInput.setClientArgs!;
      expect(args['inputType']['name'], 'TextInputType.url');
      expect(args['obscureText'], isFalse);
      expect(args['enableSuggestions'], isTrue);
      expect(args['autocorrect'], isFalse);
      expect(args['enableIMEPersonalizedLearning'], isFalse);
      expect(args['inputAction'], 'TextInputAction.done');
    });
  }

  testWidgets('Android YAML editor attaches a newline text input', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.android);
    c.openEditor('test');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CodeEditor));
    await tester.pump();
    final ime = tester.testTextInput;
    final args = ime.setClientArgs!;
    expect(args['inputAction'], 'TextInputAction.newline');
    expect(args['autocorrect'], isFalse);
    expect(args['enableDeltaModel'], isTrue);
    expect(ime.isVisible, isTrue);

    final text = _yaml(tester);
    text.selection = const CodeLineSelection.collapsed(
      index: 0,
      offset: _raw.length,
    );
    await ime.receiveAction(TextInputAction.newline);
    await tester.pump();
    expect(text.text, '$_raw\n');
    expect(c.editorSession!.modified, isTrue);
    expect(c.reloads, 0);
    // Flush re_editor's uncancellable Android cursor-blink timer.
    await tester.pump(const Duration(milliseconds: 120));
  });

  testWidgets('Android YAML handles Enter without submitting', (tester) async {
    final c = await _mount(tester, CoreTarget.android);
    c.openEditor('test');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CodeEditor));
    await tester.pump();
    final text = _yaml(tester);
    text.selection = const CodeLineSelection.collapsed(index: 0, offset: 7);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(text.text, 'rules: \n["MATCH,DIRECT"]');
    expect(c.editorSession!.modified, isTrue);
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    expect(text.text, 'rules: \n\n["MATCH,DIRECT"]');
    expect(tester.testTextInput.isVisible, isTrue);
    expect(c.reloads, 0);
    await tester.pump(const Duration(milliseconds: 120));
  });

  testWidgets(
    'configuration text menu stays Chinese with an English system locale',
    (tester) async {
      tester.platformDispatcher.localeTestValue = const Locale('en', 'US');
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        return switch (call.method) {
          'Clipboard.hasStrings' => {'value': true},
          'Clipboard.getData' => {'text': 'pasted'},
          _ => null,
        };
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final android = defaultTargetPlatform == TargetPlatform.android;
      await _mount(tester, android ? CoreTarget.android : CoreTarget.desktop);
      await tester.tap(android ? find.byTooltip('添加配置') : find.text('添加'));
      await tester.pumpAndSettle();
      final name = find.byType(TextField).first;
      await tester.enterText(name, 'alpha beta');
      await tester.pumpAndSettle();
      final controller = tester.widget<TextField>(name).controller!;
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText).first,
      );
      final render = editable.renderEditable;
      final point = render.localToGlobal(
        render.getLocalRectForCaret(const TextPosition(offset: 2)).center,
      );
      if (android) {
        await tester.longPressAt(point);
      } else {
        controller.selection = const TextSelection(
          baseOffset: 0,
          extentOffset: 5,
        );
        await tester.pump();
        await tester.tapAt(
          point,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
      }
      await tester.pumpAndSettle();
      for (final label in ['剪切', '复制', '粘贴', '全选']) {
        expect(find.text(label), findsOneWidget);
      }
      for (final label in ['Cut', 'Copy', 'Paste', 'Select all']) {
        expect(find.text(label), findsNothing);
      }
      await _tap(tester, '粘贴');
      expect(controller.text, 'pasted beta');
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );

  for (final target in CoreTarget.values) {
    testWidgets(
      '$target previews an inactive local profile without applying it',
      (tester) async {
        final other = Profile(
          id: 'local',
          name: '离线配置',
          updatedAt: DateTime(2026),
          rawYaml:
              'mixed-port: 3456\nsecret: private-test\nexternal-controller: 127.0.0.1:9000\nrules: ["MATCH,REJECT"]',
        );
        final c = await _mount(tester, target, extraProfiles: [other]);
        c.settings.mode = 'global';
        final before = List.of(c.profiles);
        await tester.tap(_profileMenu('local'));
        await tester.pumpAndSettle();
        expect(
          find.text('更新'),
          target == CoreTarget.android ? findsNothing : findsOneWidget,
        );
        expect(find.text('覆写'), findsNothing);
        await _tap(tester, '预览');
        expect(find.text('预览 · 离线配置'), findsOneWidget);
        expect(find.text('保存'), findsNothing);
        final field = _yamlWidget(tester);
        expect(field.readOnly, isTrue);
        final text = field.controller!.text;
        if (target == CoreTarget.android) {
          await tester.tap(find.byType(CodeEditor));
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(_yaml(tester).text, text);
        }
        expect(
          text,
          buildRuntimeConfig(
            profile: other,
            routing: c.settings.routing,
            isAndroid: target == CoreTarget.android,
            mixedPort: target == CoreTarget.web ? 7777 : null,
          ),
        );
        expect(text, contains('MATCH,REJECT'));
        expect(text, isNot(contains('private-test')));
        expect(text, isNot(contains('external-controller')));
        expect(c.editorHasChanges, isFalse);
        await tester.tap(
          target == CoreTarget.android ? find.byTooltip('返回') : find.text('返回'),
        );
        await tester.pumpAndSettle();
        expect(c.activeProfileId, 'test');
        expect(c.profiles, before);
        expect(c.reloads, 0);
      },
    );

    testWidgets('$target back or Escape dismisses only the open profile menu', (
      tester,
    ) async {
      final c = await _mount(tester, target);
      await tester.tap(_profileMenu('test'));
      await tester.pumpAndSettle();
      expect(find.text('删除'), findsOneWidget);
      if (target == CoreTarget.android) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      }
      await tester.pumpAndSettle();
      expect(find.text('删除'), findsNothing);
      expect(c.activeTab, 'profiles');
      expect(c.activeProfileId, 'test');
      expect(c.editorSession, isNull);
    });

    if (target != CoreTarget.android) {
      testWidgets(
        '$target short actions keep bulk update and full dialog title',
        (tester) async {
          final c = await _mount(tester, target);
          expect(find.text('全部更新'), findsNothing);
          expect(find.text('添加订阅'), findsNothing);
          await _tap(tester, '更新');
          expect(c.bulkUpdates, 1);
          await _tap(tester, '添加');
          expect(find.text('添加配置'), findsOneWidget);
          expect(find.text('订阅链接'), findsOneWidget);
          expect(find.text('本地文件'), findsOneWidget);
        },
      );

      testWidgets('$target newest profile menu fits above the bottom edge', (
        tester,
      ) async {
        final c = await _mount(
          tester,
          target,
          extraProfiles: [
            for (var i = 0; i < 17; i++)
              Profile(
                id: 'old$i',
                name: '旧配置$i',
                rawYaml: _raw,
                updatedAt: DateTime(2026),
              ),
          ],
        );
        tester.view.physicalSize = const Size(1000, 620);
        await tester.pumpAndSettle();
        final menu = _profileMenu('test');
        await tester.ensureVisible(menu);
        await tester.pumpAndSettle();
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('删除').hitTestable(), findsOneWidget);
        expect(
          tester.getBottomLeft(find.text('删除')).dy,
          lessThan(tester.getTopLeft(menu).dy),
        );
        await _tap(tester, '删除');
        expect(c.profiles, hasLength(17));
        expect(c.profiles.any((p) => p.id == 'test'), isFalse);
      });
    }

    testWidgets(
      '$target shows existing profiles and new imports oldest first',
      (tester) async {
        final c = await _mount(
          tester,
          target,
          extraProfiles: [
            Profile(
              id: 'old',
              name: '旧配置',
              rawYaml: _raw,
              updatedAt: DateTime(2026),
            ),
          ],
        );
        await c.addLocalProfile(name: '新配置', content: _replacement);
        await tester.pumpAndSettle();
        expect(c.activeProfile.name, '新配置');
        final selected = c.activeProfileId;
        await c.saveProfile(profileId: 'old', name: '改名后的旧配置');
        await tester.pumpAndSettle();
        final first = tester.getTopLeft(find.text('改名后的旧配置'));
        final second = tester.getTopLeft(find.text('示例配置'));
        final third = tester.getTopLeft(find.text('新配置'));
        if (target == CoreTarget.android) {
          expect(first.dy, lessThan(second.dy));
          expect(second.dy, lessThan(third.dy));
        } else {
          expect(first.dx, lessThan(second.dx));
          expect(second.dx, lessThan(third.dx));
          expect(first.dy, second.dy);
          expect(second.dy, third.dy);
        }
        expect(c.activeProfileId, selected);
      },
    );

    testWidgets(
      '$target saving a subscription fetches the submitted URL exactly once',
      (tester) async {
        final c = await _mount(tester, target);
        await _menu(tester);
        expect(c.editingProfileId, isNull);
        expect(find.text('编辑配置'), findsOneWidget);
        expect(find.text('名称'), findsOneWidget);
        expect(find.text('订阅地址'), findsOneWidget);
        expect(find.text(_url), findsOneWidget);
        expect(find.text('配置文件'), findsOneWidget);
        expect(find.text('上传'), findsOneWidget);
        expect(find.textContaining('0.1 KB · '), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField).last).maxLines,
          2,
        );
        expect(
          tester.getSize(find.byType(ProfileDialog)).width,
          lessThanOrEqualTo(448),
        );
        final fields = find.byType(TextField);
        expect(_enabled(tester), isTrue);
        await _enter(tester, fields.first, '');
        expect(_enabled(tester), isFalse);
        await _enter(tester, fields.first, '   ');
        expect(_enabled(tester), isFalse);
        await _enter(tester, fields.first, ' 更新名称 ');
        expect(_enabled(tester), isTrue);
        await _enter(tester, fields.first, '示例配置');
        expect(_enabled(tester), isTrue);
        await _enter(tester, fields.last, 'bad address');
        expect(_enabled(tester), isTrue);
        await _tap(tester, '保存');
        expect(find.textContaining('有效的 HTTP'), findsOneWidget);
        expect(c.downloads.urls, isEmpty);
        expect(c.activeProfile.name, '示例配置');
        expect(_enabled(tester), isTrue);
        await _enter(tester, fields.last, _url);
        expect(_enabled(tester), isTrue);
        await _tap(tester, '保存');
        expect(find.byType(ProfileDialog), findsNothing);
        expect(c.activeProfile.name, '示例配置');
        expect(c.activeProfile.url, _url);
        expect(c.downloads.urls, [_url]);
        expect(c.activeProfile.rawYaml, _replacement);
        expect(c.reloads, 1);

        c.downloads.body = _raw;
        await _menu(tester);
        await _enter(tester, fields.first, ' 更新名称 ');
        await _enter(tester, fields.last, '');
        expect(_enabled(tester), isFalse);
        await _enter(tester, fields.last, '   ');
        expect(_enabled(tester), isFalse);
        await _enter(tester, fields.last, ' $_newUrl ');
        await _tap(tester, '保存');
        expect(find.byType(ProfileDialog), findsNothing);
        expect(c.activeProfile.name, '更新名称');
        expect(c.activeProfile.url, _newUrl);
        expect(c.downloads.urls, [_url, _newUrl]);
        expect(c.activeProfile.rawYaml, _raw);
        expect(c.reloads, 2);
      },
    );
  }

  testWidgets('failed subscription save keeps both inputs for retry', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.android, width: 900);
    final original = c.activeProfile;
    c.downloads.body = null;
    await _menu(tester);
    await _enter(tester, find.byType(TextField).first, '新名称');
    await _enter(tester, find.byType(TextField).last, _newUrl);
    await _tap(tester, '保存');
    expect(find.textContaining('订阅下载失败'), findsOneWidget);
    expect(find.text('新名称'), findsOneWidget);
    expect(find.text(_newUrl), findsOneWidget);
    expect(_enabled(tester), isTrue);
    expect(c.downloads.urls, [_newUrl]);
    expect(c.activeProfile, same(original));
    expect(c.reloads, 0);

    c.downloads.body = _replacement;
    await _tap(tester, '保存');
    expect(find.byType(ProfileDialog), findsNothing);
    expect(c.downloads.urls, [_newUrl, _newUrl]);
    expect(c.activeProfile.name, '新名称');
    expect(c.activeProfile.url, _newUrl);
    expect(c.activeProfile.rawYaml, _replacement);
    expect(c.reloads, 1);
  });

  testWidgets(
    'Escape dismisses the palette and its profile dialog separately',
    (tester) async {
      final c = await _mount(tester, CoreTarget.desktop);
      await _openPalette(tester, c);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(CommandPaletteDialog), findsNothing);
      await _editFromPalette(tester, c);
      expect(find.byType(ProfileDialog), findsOneWidget);
      expect(find.byType(CommandPaletteDialog), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ProfileDialog), findsNothing);
      expect(find.byType(DesktopShell), findsOneWidget);
    },
  );

  testWidgets(
    'the Web login gate blocks commands and closes open profile dialogs',
    (tester) async {
      final c = await _mount(tester, CoreTarget.web);
      await _menu(tester);
      expect(find.text(_url), findsOneWidget);
      c.disconnect();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(_url), findsNothing);
      expect(find.byType(ProfileDialog), findsNothing);
      expect(find.byTooltip('打开命令面板'), findsNothing);
      final host = tester.element(find.byType(WebShell));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildCxTheme(dark: false),
          home: Material(
            child: CommandPaletteDialog(controller: c, hostContext: host),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('编辑配置'), findsNothing);
      expect(find.text('预览配置'), findsNothing);
      expect(find.text('添加订阅...'), findsNothing);
    },
  );

  testWidgets(
    'Web preview and nested YAML edit use a centered modal, not a page slide',
    (tester) async {
      final c = await _mount(tester, CoreTarget.web);
      final bounds = tester.getRect(find.byType(WebShell));

      await _menu(tester, '预览');
      final dialog = find.byKey(const ValueKey('web-editor-dialog'));
      expect(dialog, findsOneWidget);
      expect(find.text('预览 · 示例配置'), findsOneWidget);
      final previewRect = tester.getRect(dialog);
      expect(previewRect.width, closeTo(760, 0.1));
      expect(
        previewRect.height,
        closeTo((bounds.height - 64).clamp(260.0, 620.0), 0.1),
      );
      expect(previewRect.center.dx, closeTo(bounds.center.dx, 0.1));
      expect(previewRect.center.dy, closeTo(bounds.center.dy, 0.1));
      expect(previewRect.width, lessThan(bounds.width));
      expect(previewRect.height, lessThan(bounds.height));
      expect(find.byType(CxSlideOverlay), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(c.editorSession, isNull);

      await _menu(tester, '预览');
      expect(dialog, findsOneWidget);
      await tester.tapAt(bounds.topLeft + const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(c.editorSession, isNull);

      await _menu(tester);
      expect(find.byType(ProfileDialog), findsOneWidget);
      await _tapDialog(tester, '编辑');
      expect(find.byType(ProfileDialog), findsNothing);
      expect(dialog, findsOneWidget);
      expect(find.text('编辑 · 示例配置'), findsOneWidget);
      expect(find.byType(ProfileEditorView), findsOneWidget);
      expect(find.byType(CxSlideOverlay), findsNothing);
      expect(c.activeProfile.rawYaml, _raw);
      await _enterYaml(tester, _replacement);
      await _tap(tester, '保存');
      expect(dialog, findsNothing);
      expect(c.downloads.urls, isEmpty);
      expect(c.activeProfile.rawYaml, _replacement);
      expect(c.reloads, 1);
    },
  );

  for (final openEditor in [false, true]) {
    testWidgets(
      'replacing through the palette ${openEditor ? 'opens the saved YAML' : 'retires the old editor'}',
      (tester) async {
        final c = await _mount(tester, CoreTarget.desktop);
        c.openEditor('test');
        await tester.pumpAndSettle();
        await _editFromPalette(tester, c);
        c.file = _replacement;
        await _tap(tester, '上传');
        await _tapDialog(tester, openEditor ? '编辑' : '保存');
        if (openEditor) {
          expect(_yaml(tester).text, _raw);
          expect(c.activeProfile.rawYaml, _raw);
          await _enterYaml(tester, _replacement);
          await _tap(tester, '保存');
        }
        expect(find.byType(ProfileEditorView), findsNothing);
        expect(c.downloads.urls, isEmpty);
        expect(c.activeProfile.rawYaml, _replacement);
        expect(c.reloads, 1);
      },
    );
  }

  for (final target in CoreTarget.values) {
    testWidgets(
      '$target opening YAML defers the subscription refresh until Save',
      (tester) async {
        final c = await _mount(tester, target);
        await _menu(tester);
        await _tap(tester, '编辑');
        expect(c.downloads.urls, isEmpty);
        expect(_yaml(tester).text, _raw);
        c.downloads.body = null;
        await _tap(tester, '保存');
        expect(c.downloads.urls, [_url]);
        expect(c.editorSession?.text, _raw);
        expect(_enabled(tester), isTrue);
        expect(c.reloads, 0);
        c.downloads.body = _replacement;
        await _tap(tester, '保存');
        expect(c.editorSession, isNull);
        expect(c.downloads.urls, [_url, _url]);
        expect(c.activeProfile.rawYaml, _replacement);
        expect(c.reloads, 1);
      },
    );

    testWidgets(
      '$target saving unchanged local metadata and YAML closes without reloading',
      (tester) async {
        final c = await _mount(tester, target, local: true);
        await _menu(tester);
        expect(_enabled(tester), isTrue);
        await _tap(tester, '保存');
        expect(find.byType(ProfileDialog), findsNothing);

        c.openEditor('test');
        await tester.pumpAndSettle();
        expect(_enabled(tester), isTrue);
        await _tap(tester, '保存');
        expect(find.byType(ProfileEditorView), findsNothing);
        expect(c.editorSession, isNull);
        expect(c.downloads.urls, isEmpty);
        expect(c.activeProfile.rawYaml, _raw);
        expect(c.reloads, 0);
      },
    );

    testWidgets('$target back protects only modified YAML', (tester) async {
      final c = await _mount(tester, target);
      c.openEditor('test');
      await tester.pumpAndSettle();
      final editor = c.editorSession;
      await _enterYaml(tester, '');
      expect(_enabled(tester), isFalse);
      await _enterYaml(tester, '  \n\t ');
      expect(_enabled(tester), isFalse);
      await _tap(tester, '保存');
      expect(c.editorSession, same(editor));
      expect(c.reloads, 0);
      await _enterYaml(tester, _replacement);
      expect(_enabled(tester), isTrue);
      await _back(tester, target);
      expect(find.text('放弃未保存的修改？'), findsOneWidget);
      expect(c.editorSession, same(editor));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ProfileDialog), findsNothing);
      expect(_yaml(tester).text, _replacement);

      switch (target) {
        case CoreTarget.android:
          await tester.tap(find.byTooltip('返回'));
        case CoreTarget.desktop:
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        case CoreTarget.web:
          await tester.tapAt(const Offset(5, 5));
      }
      await tester.pumpAndSettle();
      await _tap(tester, '放弃修改');
      expect(c.editorSession, isNull);
      expect(c.activeProfile.rawYaml, _raw);
      expect(c.reloads, 0);

      c.openEditor('test');
      await tester.pumpAndSettle();
      await _enterYaml(tester, _replacement);
      await _enterYaml(tester, _raw);
      expect(_enabled(tester), isTrue);
      await _back(tester, target);
      expect(c.editorSession, isNull);
      expect(find.byType(ProfileDialog), findsNothing);
    });

    testWidgets('$target cannot dismiss or replace a saving editor', (
      tester,
    ) async {
      final c = await _mount(tester, target);
      c.openEditor('test');
      await tester.pumpAndSettle();
      final editor = c.editorSession!;
      await _enterYaml(tester, _replacement);
      final pending = c.applying = Completer<void>();
      await tester.tap(find.text('保存'));
      await tester.pump();
      expect(editor.saving, isTrue);
      expect(_enabled(tester, '保存中...'), isFalse);
      expect(_yamlWidget(tester).readOnly, isTrue);
      await tester.tap(find.text('保存中...'));
      await _back(tester, target);
      if (target == CoreTarget.web) await tester.tapAt(const Offset(5, 5));
      if (target == CoreTarget.desktop) await tester.tap(find.text('日志'));
      await tester.binding.handlePopRoute();
      c.closeEditor(discard: true);
      c.setTab('logs');
      c.previewProfile('test');
      await tester.pumpAndSettle();
      expect(find.byType(ProfileDialog), findsNothing);
      expect(c.editorSession, same(editor));
      expect(c.activeTab, 'profiles');
      expect(c.reloads, 1);
      pending.complete();
      await tester.pumpAndSettle();
      expect(c.activeProfile.rawYaml, _replacement);
      expect(c.editorSession, isNull);
      expect(c.reloads, 1);
    });
  }

  testWidgets('a Web save survives editor remount, failure and retry', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.web);
    c.openEditor('test');
    await tester.pumpAndSettle();
    await _enterYaml(tester, _replacement);
    final pending = c.applying = Completer<void>();
    await _tap(tester, '保存');
    await _showShell(tester, c, CoreTarget.desktop);
    expect(find.text('保存中...'), findsOneWidget);
    expect(_yaml(tester).text, _replacement);
    expect(_yamlWidget(tester).readOnly, isTrue);
    await _paletteCommand(tester, c, '前往 日志');
    expect(c.activeTab, 'profiles');
    expect(find.byType(ProfileDialog), findsNothing);
    pending.completeError(const FormatException('无法加载配置'));
    await tester.pumpAndSettle();
    expect(c.editorHasChanges, isTrue);
    expect(c.activeProfile.rawYaml, _raw);
    expect(_yamlWidget(tester).readOnly, isFalse);
    expect(_enabled(tester), isTrue);
    c.applying = null;
    await _tap(tester, '保存');
    expect(c.editorSession, isNull);
    expect(c.activeProfile.rawYaml, _replacement);
    expect(c.reloads, 2);
  });

  testWidgets('a late text change stays editable after the submitted save', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.desktop);
    c.openEditor('test');
    c.editorSession!.textChanged(_replacement);
    await tester.pumpAndSettle();
    final pending = c.applying = Completer<void>();
    await tester.tap(find.text('保存'));
    _yaml(tester).text = _raw;
    await tester.pump();
    pending.complete();
    await tester.pumpAndSettle();
    expect(c.activeProfile.rawYaml, _replacement);
    expect(c.editorHasChanges, isTrue);
    expect(_yaml(tester).text, _raw);
    await _tap(tester, '保存');
    expect(c.activeProfile.rawYaml, _raw);
    expect(c.editorSession, isNull);
    expect(c.reloads, 2);
  });

  testWidgets(
    'a busy update hides the menu and tapping its placeholder only selects',
    (tester) async {
      final other = Profile(
        id: 'other',
        name: 'Other',
        rawYaml: _replacement,
        url: _url,
        updatedAt: DateTime(2026),
      );
      final c = await _mount(tester, CoreTarget.web, extraProfiles: [other]);
      c.updatingProfiles.add(other.id);
      c.toggleTheme();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_profileMenu(other.id), findsNothing);
      expect(find.byType(ProfileUpdateSpinner), findsOneWidget);
      expect(find.byTooltip('更新中...'), findsNothing);
      await tester.tap(find.byType(ProfileUpdateSpinner));
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.activeProfileId, 'other');
      expect(c.reloads, 1);
    },
  );

  testWidgets(
    'Ctrl/Cmd K and Escape target the topmost dialog, then the YAML editor',
    (tester) async {
      final c = await _mount(tester, CoreTarget.desktop);
      await tester.pumpWidget(
        CxMaterialApp(
          dark: false,
          home: AppScope(
            controller: c,
            child: const Material(child: AdaptiveShell()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      c.openEditor('test');
      await tester.pumpAndSettle();
      await _enterYaml(tester, _replacement);
      final modifier = defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      Future<void> shortcut() async {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();
      }

      await shortcut();
      expect(find.byType(CommandPaletteDialog), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(CommandPaletteDialog), findsNothing);
      expect(find.byType(ProfileDialog), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('放弃修改'), findsOneWidget);
      await shortcut();
      expect(find.byType(CommandPaletteDialog), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ProfileDialog), findsNothing);
      expect(_yaml(tester).text, _replacement);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await _tap(tester, '放弃修改');
      expect(c.editorSession, isNull);
      c.openEditor('test');
      await tester.pumpAndSettle();
      await shortcut();
      expect(find.byType(CommandPaletteDialog), findsOneWidget);
      await _enter(tester, find.byType(TextField).last, '编辑');
      await _tap(tester, '编辑配置');
      await _tapDialog(tester, '保存');
      expect(c.downloads.urls, [_url]);
      expect(c.activeProfile.rawYaml, _replacement);
      expect(c.editorSession, isNull);
      expect(find.byType(ProfileEditorView), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('sidebar and palette navigate only after confirmation', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.desktop);
    c.openEditor('test');
    await tester.pumpAndSettle();
    await _enterYaml(tester, _replacement);
    final editor = c.editorSession!;
    c.setTab('logs');
    c.closeEditor();
    c.openEditor('test');
    await c.deleteProfile('test');
    expect(c.activeProfile.id, 'test');
    expect(c.editorSession, same(editor));
    expect(c.activeTab, 'profiles');
    await _tap(tester, '日志');
    expect(c.activeTab, 'profiles');
    await _tap(tester, '取消');
    expect(_yaml(tester).text, _replacement);
    await _paletteCommand(tester, c, '前往 日志');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(c.editorSession, same(editor));
    expect(c.activeTab, 'profiles');
    await _paletteCommand(tester, c, '预览配置');
    await _tap(tester, '放弃修改');
    expect(c.editorSession?.readOnly, isTrue);
    await _tap(tester, '日志');
    expect(c.editorSession, isNull);
    expect(c.activeTab, 'logs');
    c.openEditor('test');
    c.editorSession!.textChanged(_replacement);
    await tester.pumpAndSettle();
    await _paletteCommand(tester, c, '前往 日志');
    await _tap(tester, '放弃修改');
    expect(c.activeTab, 'logs');
    expect(c.editorSession, isNull);
    expect(c.activeProfile.rawYaml, _raw);
    expect(c.reloads, 0);
  });

  testWidgets('a repeated or stale confirmation cannot discard a newer draft', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.web);
    c.openEditor('test');
    c.editorSession!.textChanged(_replacement);
    await tester.pumpAndSettle();
    final outside = tester
        .widget<GestureDetector>(
          find.byKey(const ValueKey('web-editor-barrier')),
        )
        .onTap!;
    outside();
    outside();
    await tester.pumpAndSettle();
    expect(find.byType(ProfileDialog), findsOneWidget);
    c.closeEditor(discard: true);
    c.openEditor('test');
    await tester.pumpAndSettle();
    await _enterYaml(tester, 'rules: []');
    await _tap(tester, '放弃修改');
    expect(find.byType(ProfileDialog), findsNothing);
    expect(_yaml(tester).text, 'rules: []');
    expect(c.editorHasChanges, isTrue);
    expect(c.reloads, 0);
  });

  testWidgets('a stale palette cannot act on a new editor or profile', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.desktop);
    c.openEditor('test');
    await tester.pumpAndSettle();
    await _openPalette(tester, c);
    c.openEditor('test');
    await tester.pump();
    await _enterYaml(tester, _replacement);
    await tester.enterText(find.byType(TextField).last, '前往');
    await tester.pumpAndSettle();
    await _tap(tester, '前往 日志');
    expect(c.activeTab, 'profiles');
    expect(find.byType(ProfileDialog), findsNothing);
    expect(_yaml(tester).text, _replacement);

    await _openPalette(tester, c);
    await tester.enterText(find.byType(TextField).last, '预览');
    await tester.pumpAndSettle();
    c.profiles = [];
    await _tap(tester, '预览配置');
    expect(tester.takeException(), isNull);
    expect(find.byType(ProfileDialog), findsNothing);
    expect(_yaml(tester).text, _replacement);
  });

  testWidgets('a palette refresh or upload cannot discard unsaved YAML', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.desktop);
    c.openEditor('test');
    await tester.pumpAndSettle();
    await _enterYaml(tester, 'rules: []');
    await _editFromPalette(tester, c);
    await _tapDialog(tester, '保存');
    expect(find.textContaining('未保存的修改'), findsOneWidget);
    expect(c.downloads.urls, isEmpty);
    c.file = _replacement;
    await _tap(tester, '上传');
    await _tap(tester, '编辑');
    expect(find.textContaining('未保存的修改'), findsOneWidget);
    await _tap(tester, '取消');
    expect(_yaml(tester).text, 'rules: []');
    expect(c.activeProfile.rawYaml, _raw);
    expect(c.reloads, 0);
  });

  testWidgets('local profiles require an edit name even with an upload', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.android, local: true, width: 900);
    await _menu(tester);
    final name = find.byType(TextField);
    await _enter(tester, name, '');
    expect(_enabled(tester), isFalse);
    c.file = _raw;
    await _tap(tester, '上传');
    expect(_enabled(tester), isFalse);
    await _enter(tester, name, '示例配置');
    expect(_enabled(tester), isTrue);
    await _tap(tester, '保存');
    expect(find.byType(ProfileDialog), findsNothing);
    expect(c.activeProfile.name, '示例配置');
    expect(c.reloads, 0);

    await _menu(tester);
    await _enter(tester, name, '   ');
    c.file = _replacement;
    await _tap(tester, '上传');
    expect(_enabled(tester), isFalse);
    await _tap(tester, '保存');
    expect(find.byType(ProfileDialog), findsOneWidget);
    expect(c.editorSession, isNull);
    expect(c.activeProfile.rawYaml, _raw);
    expect(c.reloads, 0);
    await _enter(tester, name, ' 本地配置 ');
    expect(_enabled(tester), isTrue);
    await _tap(tester, '保存');
    expect(c.activeProfile.name, '本地配置');
    expect(c.activeProfile.rawYaml, _replacement);
    expect(c.reloads, 1);
  });

  for (final yaml in [false, true]) {
    final source = yaml ? 'YAML editor' : 'profile dialog';
    testWidgets('$source updates the card time on an identical download', (
      tester,
    ) async {
      final c = await _mount(tester, CoreTarget.web);
      final before = c.activeProfile.updatedAt;
      c.downloads.body = _raw;
      expect(find.text('刚刚'), findsNothing);
      await _menu(tester);
      if (yaml) await _tap(tester, '编辑');
      await _tap(tester, '保存');
      expect(c.downloads.urls, [_url]);
      expect(c.activeProfile.rawYaml, _raw);
      expect(c.activeProfile.updatedAt.isAfter(before), isTrue);
      expect(find.text('刚刚'), findsOneWidget);
    });

    testWidgets('$source handles a dialog upload of identical YAML', (
      tester,
    ) async {
      final c = await _mount(tester, CoreTarget.desktop);
      await _menu(tester);
      c.file = _raw;
      await _tap(tester, '上传');
      if (yaml) await _tap(tester, '编辑');
      await _tap(tester, '保存');
      expect(find.byType(ProfileDialog), findsNothing);
      expect(c.editorSession, isNull);
      expect(c.downloads.urls, yaml ? [_url] : isEmpty);
      expect(c.activeProfile.rawYaml, yaml ? _replacement : _raw);
    });
  }

  testWidgets('a failed second upload never saves the first candidate', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.android, local: true);
    await _menu(tester);
    c.file = _replacement;
    await _tap(tester, '上传');
    c.failRead = true;
    await _tap(tester, '上传');
    expect(find.textContaining('读取文件失败'), findsOneWidget);
    expect(_enabled(tester), isTrue);
    await _tap(tester, '保存');
    expect(find.byType(ProfileDialog), findsNothing);
    expect(c.activeProfile.rawYaml, _raw);
    expect(c.reloads, 0);
  });

  for (final (target, width) in [
    (CoreTarget.android, 390.0),
    (CoreTarget.android, 900.0),
    (CoreTarget.desktop, 1100.0),
    (CoreTarget.web, 1100.0),
  ]) {
    testWidgets('$target $width keeps add and edit drafts on backdrop taps', (
      tester,
    ) async {
      final c = await _mount(tester, target, width: width);
      final kind = target == CoreTarget.android
          ? PointerDeviceKind.touch
          : PointerDeviceKind.mouse;
      for (final add in [true, false]) {
        if (add) {
          await tester.tap(
            width < 600 ? find.byTooltip('添加配置') : find.text('添加'),
          );
          await tester.pumpAndSettle();
        } else {
          await _menu(tester);
        }
        final fields = find.byType(TextField);
        await tester.enterText(fields.first, '未保存的名称');
        await tester.enterText(fields.last, 'https://example.invalid/draft');
        await tester.tapAt(const Offset(5, 5), kind: kind);
        await tester.pumpAndSettle();
        expect(find.byType(ProfileDialog), findsOneWidget);
        expect(find.text('未保存的名称'), findsOneWidget);
        expect(find.text('https://example.invalid/draft'), findsOneWidget);
        expect(c.activeProfile.name, '示例配置');
        expect(c.activeProfile.url, _url);
        expect(c.reloads, 0);
        await _tap(tester, '取消');
        expect(find.byType(ProfileDialog), findsNothing);
      }
    });
  }

  testWidgets('cancel, Escape, back and close discard the draft', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.android, dark: true);
    for (final action in ['取消', 'escape', 'back', 'close']) {
      await _menu(tester);
      await tester.enterText(find.byType(TextField).first, '没有保存');
      c.file = _replacement;
      await _tap(tester, '上传');
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.textContaining('KB · 刚刚'), findsOneWidget);
      switch (action) {
        case '取消':
          await tester.tap(find.text('取消'));
        case 'escape':
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        case 'back':
          await tester.binding.handlePopRoute();
        case 'close':
          await tester.tap(find.byTooltip('关闭'));
      }
      await tester.pumpAndSettle();
      expect(find.byType(ProfileDialog), findsNothing, reason: action);
      expect(c.activeProfile.name, '示例配置');
      expect(c.activeProfile.rawYaml, _raw);
      expect(c.reloads, 0);
    }
  });

  for (final importing in [false, true]) {
    testWidgets(
      '${importing ? 'import' : 'edit'} cannot submit twice or close while applying',
      (tester) async {
        final c = await _mount(tester, CoreTarget.desktop);
        c.file = _replacement;
        if (importing) {
          await _tap(tester, '添加');
          await _tap(tester, '本地文件');
          await _tap(tester, '点击选择本地配置文件');
        } else {
          await _menu(tester);
          await _tap(tester, '上传');
        }
        final applying = c.applying = Completer<void>();
        final action = importing ? '导入' : '保存';
        await tester.tap(find.text(action));
        await tester.pump();
        expect(_enabled(tester, '$action中...'), isFalse);
        await tester.tap(find.text('$action中...'));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.binding.handlePopRoute();
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(find.byType(ProfileDialog), findsOneWidget);
        expect(c.reloads, 1);
        applying.complete();
        await tester.pumpAndSettle();
        expect(find.byType(ProfileDialog), findsNothing);
        expect(c.reloads, 1);
      },
    );
  }

  testWidgets('replacement is validated and only applied on save', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.android, local: true);
    await _menu(tester);
    expect(find.text('订阅地址'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).decoration!.hintText,
      '请输入配置名称',
    );
    await tester.enterText(find.byType(TextField), '新名称');
    c.file = 'rules: [';
    await _tap(tester, '上传');
    await _tap(tester, '保存');
    expect(find.byType(ProfileDialog), findsOneWidget);
    expect(c.activeProfile.name, '示例配置');
    expect(c.reloads, 0);
    c.file = _replacement;
    await _tap(tester, '上传');
    expect(c.activeProfile.rawYaml, _raw);
    await _tap(tester, '保存');
    expect(c.activeProfile.name, '新名称');
    expect(c.activeProfile.rawYaml, _replacement);
    expect(c.activeProfile.url, isEmpty);
    expect(c.reloads, 1);
  });

  for (final target in CoreTarget.values) {
    testWidgets(
      '$target Edit ignores all unsaved dialog fields and only edits stored YAML',
      (tester) async {
        final c = await _mount(tester, target);
        final original = c.activeProfile;
        await _menu(tester);
        await _enter(tester, find.byType(TextField).first, '重命名');
        await _enter(tester, find.byType(TextField).last, _newUrl);
        c.file = _replacement;
        await _tap(tester, '上传');
        await tester.tap(find.text('编辑'));
        await tester.pump();
        expect(find.text('保存中...'), findsNothing);
        await tester.pumpAndSettle();
        expect(find.text('编辑 · 示例配置'), findsOneWidget);
        expect(_yaml(tester).text, _raw);
        expect(c.activeProfile, same(original));
        expect(c.editorHasChanges, isFalse);
        expect(c.downloads.urls, isEmpty);
        expect(c.reloads, 0);
        await _enterYaml(tester, _replacement);
        await _tap(tester, '保存');
        expect(c.activeProfile.rawYaml, _replacement);
        expect(c.activeProfile.name, original.name);
        expect(c.activeProfile.url, _url);
        expect(c.editorSession, isNull);
        expect(c.downloads.urls, isEmpty);
        expect(c.reloads, 1);
      },
    );
  }

  testWidgets('opening an inactive profile ignores empty name and upload', (
    tester,
  ) async {
    final c = await _mount(
      tester,
      CoreTarget.android,
      extraProfiles: [
        Profile(
          id: 'other',
          name: '备用',
          rawYaml: 'mode: rule',
          updatedAt: DateTime(2025),
        ),
      ],
    );
    await tester.tap(_profileMenu('other'));
    await tester.pumpAndSettle();
    await _tap(tester, '编辑');
    expect(find.text('订阅地址'), findsNothing);
    await _enter(tester, find.byType(TextField), '');
    expect(_enabled(tester), isFalse);
    c.file = _replacement;
    await _tap(tester, '上传');
    await _tap(tester, '编辑');
    expect(c.editingProfileId, 'other');
    expect(_yaml(tester).text, 'mode: rule');
    expect(c.editorHasChanges, isFalse);
    await _back(tester, CoreTarget.android);
    expect(c.editorSession, isNull);
    expect(c.profiles.last.rawYaml, 'mode: rule');
    expect(c.profiles.last.name, '备用');
    expect(c.activeProfileId, 'test');
    expect(c.reloads, 0);
  });

  testWidgets(
    'import retries invalid input and unreadable files without losing the name',
    (tester) async {
      final c = await _mount(tester, CoreTarget.desktop);
      await _tap(tester, '添加');
      final fields = find.byType(TextField);
      expect(_enabled(tester, '导入'), isFalse);
      await _enter(tester, fields.first, '自定义名称');
      await _enter(tester, fields.last, '   ');
      expect(_enabled(tester, '导入'), isFalse);
      await _tap(tester, '导入');
      expect(
        tester.widget<ProfileDialog>(find.byType(ProfileDialog)).error,
        isNull,
      );
      await _enter(tester, fields.last, 'not-a-url');
      expect(_enabled(tester, '导入'), isTrue);
      await _tap(tester, '导入');
      expect(find.textContaining('有效的 HTTP'), findsOneWidget);
      expect(_enabled(tester, '导入'), isTrue);
      await _tap(tester, '本地文件');
      expect(_enabled(tester, '导入'), isFalse);
      c.failRead = true;
      await _tap(tester, '点击选择本地配置文件');
      expect(find.text('读取文件失败：文件不可读'), findsOneWidget);
      expect(_enabled(tester, '导入'), isFalse);
      expect(c.profiles, hasLength(1));
      c.failRead = false;
      c.file = ' \n\t ';
      await _tap(tester, '点击选择本地配置文件');
      expect(find.textContaining('配置文件内容为空'), findsOneWidget);
      expect(_enabled(tester, '导入'), isFalse);
      c.file = _replacement;
      await _tap(tester, '点击选择本地配置文件');
      expect(find.textContaining('读取文件失败'), findsNothing);
      expect(_enabled(tester, '导入'), isTrue);
      await _tap(tester, '导入');
      expect(c.activeProfile.name, '自定义名称');
      expect(c.reloads, 1);
    },
  );

  testWidgets('the import form still adds a local file under its own name', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.desktop);
    c.file = _replacement;
    await _tap(tester, '添加');
    final url = find.byType(TextField).last;
    await _enter(tester, url, _url);
    expect(_enabled(tester, '导入'), isTrue);
    await _enter(tester, url, '');
    expect(_enabled(tester, '导入'), isFalse);
    await _tap(tester, '本地文件');
    expect(
      tester.widget<TextField>(find.byType(TextField)).decoration!.hintText,
      '选填',
    );
    await _tap(tester, '点击选择本地配置文件');
    await _tap(tester, '订阅链接');
    expect(_enabled(tester, '导入'), isFalse);
    await _tap(tester, '本地文件');
    expect(_enabled(tester, '导入'), isTrue);
    await tester.tapAt(const Offset(5, 5), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.text('test.yml'), findsOneWidget);
    await _tap(tester, '导入');
    expect(find.byType(ProfileDialog), findsNothing);
    expect(c.profiles, hasLength(2));
    expect(c.activeProfile.name, 'test');
    expect(c.activeProfile.rawYaml, _replacement);
    expect(c.reloads, 1);
  });

  for (final preview in [false, true]) {
    testWidgets(
      '${preview ? 'preview' : 'edit'} YAML editor lays out directly without an outer card',
      (tester) async {
        await _mount(tester, CoreTarget.desktop);
        if (preview) {
          await _menu(tester, '预览');
        } else {
          await _menu(tester);
          await _tapDialog(tester, '编辑');
        }
        final view = find.byType(ProfileEditorView);
        expect(
          find.descendant(of: view, matching: find.byType(GlassCard)),
          findsNothing,
        );
        final surfaceFinder = find.byKey(
          const ValueKey('profile-editor-surface'),
        );
        final surface = tester.widget<Container>(surfaceFinder);
        final decoration = surface.decoration! as BoxDecoration;
        expect(decoration.color, CxColors.light.codeBg);
        expect(decoration.borderRadius, BorderRadius.circular(14));
        final border = decoration.border! as Border;
        expect(border.top.color, const Color(0x1F0F172A));
        expect(decoration.boxShadow, const [
          BoxShadow(
            color: Color(0x400F172A),
            blurRadius: 24,
            spreadRadius: -14,
            offset: Offset(0, 8),
          ),
        ]);
        final surfaceRect = tester.getRect(surfaceFinder);
        final editorRect = tester.getRect(find.byType(CodeEditor));
        expect(editorRect, surfaceRect.deflate(1));
        expect(
          tester.getRect(
            find.byKey(const ValueKey('yaml-line-number-gutter')),
          ).width,
          38,
        );
        expect(
          tester
              .widget<Container>(
                find.byKey(const ValueKey('yaml-gutter-divider')),
              )
              .color,
          Colors.white.withValues(alpha: 0.06),
        );
        expect(find.byType(DefaultCodeLineNumber), findsOneWidget);
        expect(_yamlWidget(tester).style!.cursorLineColor, isNull);
      },
    );
  }

  for (final preview in [false, true]) {
    testWidgets(
      '${preview ? 'preview' : 'edit'} YAML editor uses the code scrollbar palette',
      (tester) async {
        await _mount(tester, CoreTarget.desktop);
        if (preview) {
          await _menu(tester, '预览');
        } else {
          await _menu(tester);
          await _tapDialog(tester, '编辑');
        }
        expect(find.byType(ProfileEditorView), findsOneWidget);
        expect(find.byType(DefaultCodeLineNumber), findsOneWidget);
        final editor = _yamlWidget(tester);
        final highlight = editor.style!.codeTheme!;
        expect(highlight.languages.keys, contains('yaml'));
        expect(highlight.theme, contains('keyword'));
        final bar = find.descendant(
          of: find.byType(CodeEditor),
          matching: find.byType(Scrollbar),
        );
        expect(bar, findsOneWidget);
        expect(tester.widget<Scrollbar>(bar).thumbVisibility, isTrue);
        final theme = ScrollbarTheme.of(tester.element(bar));
        expect(theme.thumbVisibility?.resolve({}), isTrue);
        expect(theme.thickness?.resolve({}), 6);
        expect(theme.radius, const Radius.circular(999));
        expect(
          theme.thumbColor?.resolve({}),
          Colors.white.withValues(alpha: 0.22),
        );
        expect(
          theme.thumbColor?.resolve({WidgetState.hovered}),
          Colors.white.withValues(alpha: 0.34),
        );
        expect(
          theme.thumbColor?.resolve({WidgetState.dragged}),
          Colors.white.withValues(alpha: 0.34),
        );
        expect(theme.trackColor?.resolve({}), Colors.transparent);
      },
    );
  }

  testWidgets('small screen with a keyboard still allows scrolling to save', (
    tester,
  ) async {
    final c = await _mount(tester, CoreTarget.android, width: 320);
    await _menu(tester);
    await tester.enterText(find.byType(TextField).first, '小屏');
    tester.view.viewInsets = const FakeViewPadding(bottom: 430);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('保存'));
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(find.text('保存')).dy, lessThan(270));
    await _tap(tester, '保存');
    expect(c.activeProfile.name, '小屏');
    expect(c.downloads.urls, [_url]);
    expect(c.activeProfile.rawYaml, _replacement);
  });
}
