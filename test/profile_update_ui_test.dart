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

class _SwitchingController extends AppController {
  @override
  String? get switchingProfileId => 'p2';
}

Profile _profile({String id = 'p', String name = '订阅'}) => Profile(
  id: id,
  name: name,
  url: 'https://example.invalid/sub',
  rawYaml: 'rules: []',
  updatedAt: DateTime(2025),
);

Future<Iterable<ProfileCard>> _pumpTwoProfiles(
  WidgetTester tester,
  AppController controller,
) async {
  controller
    ..loaded = true
    ..profiles = [
      _profile(id: 'p1', name: '配置1'),
      _profile(id: 'p2', name: '配置2'),
    ]
    ..activeProfileId = 'p1';
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    _host(controller, const ProfilesView(isMobile: false)),
  );
  return tester.widgetList<ProfileCard>(find.byType(ProfileCard));
}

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

  testWidgets('switching profile replaces the menu with a spinner', (
    tester,
  ) async {
    final profile = _profile();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildCxTheme(dark: false),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 440,
              child: ProfileCard(
                mobile: false,
                profile: profile,
                active: false,
                updating: false,
                switching: true,
                onSelect: null,
                onUpdate: () {},
                onEdit: () {},
                onPreview: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byTooltip('更多操作'), findsNothing);
    expect(find.textContaining('切换'), findsNothing);
    expect(find.byType(ProfileUpdateSpinner), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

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

  testWidgets('subscription update disables profile switching', (tester) async {
    final controller = AppController();
    controller.updatingProfiles.add('p1');
    final cards = await _pumpTwoProfiles(tester, controller);
    expect(cards, hasLength(2));
    expect(cards.every((card) => card.onSelect == null), isTrue);
  });

  testWidgets('profile switching disables subscription updates', (
    tester,
  ) async {
    final cards = await _pumpTwoProfiles(tester, _SwitchingController());
    expect(cards, hasLength(2));
    expect(cards.every((card) => card.onSelect == null), isTrue);
    expect(cards.every((card) => card.onUpdate == null), isTrue);
    expect(
      tester.widget<SoftButton>(find.widgetWithText(SoftButton, '更新')).onTap,
      isNull,
    );
  });

  testWidgets('desktop resize keeps the first visible profile in its row', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1001, 600);
    addTearDown(tester.view.reset);
    final controller = AppController()
      ..loaded = true
      ..profiles = [
        for (var i = 119; i >= 0; i--) _profile(id: 'p$i', name: '配置$i'),
      ]
      ..activeProfileId = 'p0';
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _host(controller, const ProfilesView(isMobile: false)),
    );
    final cards = find.byType(ProfileCard);
    Scrollable.of(tester.element(cards.first)).position.jumpTo(1300);
    await tester.pumpAndSettle();
    final first = cards.hitTestable().first;
    final anchor = tester.widget<ProfileCard>(first).profile.id;
    final top = tester.getTopLeft(first).dy;
    for (final width in [1002.0, 1001.0]) {
      tester.view.physicalSize = Size(width, 600);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(ValueKey(anchor))).dy,
        closeTo(top, 0.1),
      );
      expect(tester.getTopLeft(first).dy, closeTo(top, 0.1));
    }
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

    for (final (width, columns) in [(960.0, 3), (1200.0, 4), (700.0, 2)]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pump();
      final cards = [
        for (final profile in controller.profiles.reversed)
          tester.getRect(find.byKey(ValueKey(profile.id))),
      ];
      final first = cards.first;
      expect(first.left, closeTo(20, 0.01));
      expect(cards[columns - 1].right, closeTo(width - 20, 0.01));
      for (final (i, card) in cards.indexed) {
        expect(card.width, closeTo(first.width, 0.01));
        expect(
          card.left,
          closeTo(first.left + (i % columns) * (first.width + 14), 0.01),
        );
        expect(
          card.top,
          closeTo(first.top + (i ~/ columns) * (first.height + 14), 0.01),
        );
      }
    }
  });
}
