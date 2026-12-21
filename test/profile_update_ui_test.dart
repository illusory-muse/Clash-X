import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/views/profiles/profile_cards.dart';
import 'package:clashx/ui/views/profiles/profiles_view.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(AppController controller, Widget child) => MaterialApp(
  theme: buildCxTheme(dark: false),
  home: AppScope(
    controller: controller,
    child: Material(child: Scaffold(body: child)),
  ),
);

Profile _profile({String id = 'p', String name = '订阅'}) => Profile(
  id: id,
  name: name,
  url: 'https://example.invalid/sub',
  rawYaml: 'rules: []',
  updatedAt: DateTime(2025),
);

void main() {
  for (final mobile in [false, true]) {
    testWidgets('updating profile replaces the more menu with a spinner '
        '(mobile: $mobile)', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(500, 180);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var selects = 0;
      final profile = _profile();
      Widget card({required bool updating}) => MaterialApp(
        theme: buildCxTheme(dark: false),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 440,
              child: ProfileCard(
                mobile: mobile,
                profile: profile,
                active: true,
                updating: updating,
                onSelect: () => selects++,
                onUpdate: () {},
                onEdit: () {},
                onPreview: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(card(updating: true));
      expect(find.byTooltip('更多操作'), findsNothing);
      expect(find.byTooltip('更新中...'), findsOneWidget);
      expect(find.byType(ProfileUpdateSpinner), findsOneWidget);
      final spinner = find.byType(CircularProgressIndicator);
      expect(tester.getSize(spinner), const Size(16, 16));
      expect(
        tester.getSize(find.byType(ProfileUpdateSpinner)),
        const Size(32, 32),
      );
      final progress = tester.widget<CircularProgressIndicator>(spinner);
      expect(progress.strokeWidth, 2);
      expect(progress.backgroundColor, isNotNull);
      expect(progress.valueColor, isNotNull);

      await tester.tap(find.byType(ProfileUpdateSpinner));
      expect(selects, 1);

      await tester.pumpWidget(card(updating: false));
      expect(find.byType(ProfileUpdateSpinner), findsNothing);
      expect(find.byTooltip('更多操作'), findsOneWidget);
    });
  }

  testWidgets('desktop update-all icon spins while any profile is updating', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final controller = AppController()
      ..loaded = true
      ..profiles = [_profile()]
      ..activeProfileId = 'p';
    addTearDown(controller.dispose);
    Finder spinInHeader() => find.descendant(
      of: find.widgetWithText(SoftButton, '更新'),
      matching: find.byType(RotationTransition),
    );

    await tester.pumpWidget(
      _host(controller, const ProfilesView(isMobile: false)),
    );
    expect(tester.widget<RotationTransition>(spinInHeader()).turns.value, 0);

    controller.updatingProfiles.add('p');
    await tester.pumpWidget(
      _host(controller, const ProfilesView(isMobile: false)),
    );
    expect(find.byType(ProfileUpdateSpinner), findsOneWidget);
    expect(find.byTooltip('更多操作'), findsNothing);
    final before = tester
        .widget<RotationTransition>(spinInHeader())
        .turns
        .value;
    await tester.pump(const Duration(milliseconds: 250));
    final after = tester.widget<RotationTransition>(spinInHeader()).turns.value;
    expect(after, greaterThan(before));

    controller.updatingProfiles.clear();
    await tester.pumpWidget(
      _host(controller, const ProfilesView(isMobile: false)),
    );
    expect(find.byType(ProfileUpdateSpinner), findsNothing);
    expect(find.byTooltip('更多操作'), findsOneWidget);
    expect(tester.widget<RotationTransition>(spinInHeader()).turns.value, 0);
  });

  testWidgets('desktop profiles adapt the cards per row to width', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final controller = AppController()
      ..loaded = true
      ..profiles = [
        for (var i = 0; i < 4; i++) _profile(id: 'p$i', name: '配置$i'),
      ]
      ..activeProfileId = 'p0';
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _host(controller, const ProfilesView(isMobile: false)),
    );

    final first = tester.getRect(find.byKey(const ValueKey('p3')));
    final second = tester.getRect(find.byKey(const ValueKey('p2')));
    final third = tester.getRect(find.byKey(const ValueKey('p1')));
    final fourth = tester.getRect(find.byKey(const ValueKey('p0')));
    expect(first.width, closeTo(second.width, 0.01));
    expect(second.width, closeTo(third.width, 0.01));
    expect(first.top, closeTo(second.top, 0.01));
    expect(second.top, closeTo(third.top, 0.01));
    expect(first.right, lessThan(second.left));
    expect(second.right, lessThan(third.left));
    expect(second.left - first.right, closeTo(14, 0.01));
    expect(fourth.top, greaterThan(first.bottom));
    expect(fourth.left, closeTo(first.left, 0.01));

    tester.view.physicalSize = const Size(1200, 720);
    await tester.pumpWidget(
      _host(controller, const ProfilesView(isMobile: false)),
    );
    final wideFirst = tester.getRect(find.byKey(const ValueKey('p3')));
    final wideThird = tester.getRect(find.byKey(const ValueKey('p1')));
    final wideFourth = tester.getRect(find.byKey(const ValueKey('p0')));
    expect(wideFirst.width, closeTo(279.5, 0.01));
    expect(wideFourth.top, closeTo(wideFirst.top, 0.01));
    expect(wideThird.right, lessThan(wideFourth.left));

    tester.view.physicalSize = const Size(700, 720);
    await tester.pumpWidget(
      _host(controller, const ProfilesView(isMobile: false)),
    );
    final narrowFirst = tester.getRect(find.byKey(const ValueKey('p3')));
    final narrowSecond = tester.getRect(find.byKey(const ValueKey('p2')));
    final narrowThird = tester.getRect(find.byKey(const ValueKey('p1')));
    final narrowFourth = tester.getRect(find.byKey(const ValueKey('p0')));
    expect(narrowSecond.top, closeTo(narrowFirst.top, 0.01));
    expect(narrowThird.top, greaterThan(narrowFirst.bottom));
    expect(narrowFourth.top, closeTo(narrowThird.top, 0.01));
  });
}
