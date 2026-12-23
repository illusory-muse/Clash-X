import 'package:clashx/domain/connection_parser.dart';
import 'package:clashx/domain/proxy_parser.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/features/connection_feed.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/views/connections/connections_view.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _sample({bool newer = false, String network = 'tcp'}) => {
  'connections': [
    if (newer)
      {
        'id': 'later',
        'chains': ['DIRECT'],
        'start': '2026-01-01T00:00:01Z',
      },
    for (final (host, chain) in [
      ('proxy.test', 'HK-01'),
      ('direct.test', 'DIRECT'),
      ('block.test', 'REJECT'),
      ('drop.test', 'REJECT-DROP'),
    ])
      {
        'id': host,
        'download': 12800 * 1024,
        'upload': 128 * 1024,
        'metadata': {
          'host': host,
          'network': network,
          if (host == 'proxy.test') 'processPath': r'C:\Apps\Browser.exe',
        },
        'chains': [chain, 'GLOBAL'],
      },
  ],
};

class _TrackingController extends AppController {
  final closed = <String>[];

  @override
  Future<void> closeConnection(ConnectionItem item) async =>
      closed.add(item.id);
}

void main() {
  test('looks up exact names and providers and excludes rejects', () {
    final types = parseProxies(
      {
        'reject': {'type': 'Direct'},
        'block': {'type': 'Reject'},
        'node': {'type': 'Vless'},
      },
      {
        'source': {
          'proxies': [
            {'name': 'node', 'type': 'Direct'},
            {'name': 'provider-block', 'type': 'Reject', 'provider-name': ''},
          ],
        },
      },
      [],
    ).outboundTypes;
    final items = parseConnections({
      'connections': [
        for (final (chain, provider) in [
          ('REJECT', ''),
          ('REJECT-DROP', ''),
          ('block', ''),
          ('provider-block', ''),
          ('provider-block', 'source'),
          ('COMPATIBLE', ''),
          ('reject', ''),
          (' REJECT ', ''),
          ('node', ''),
          ('node', 'source'),
        ])
          {
            'chains': [chain, 'REJECT'],
            'providerChains': [provider, ''],
          },
      ],
    }, types: types);
    expect(items.map((item) => item.chain), [
      'COMPATIBLE',
      'reject',
      ' REJECT ',
      'node',
      'node',
    ]);
    expect(items.map((item) => item.route), [
      ConnectionRoute.direct,
      ConnectionRoute.direct,
      ConnectionRoute.proxy,
      ConnectionRoute.proxy,
      ConnectionRoute.direct,
    ]);
  });

  test(
    'duplicate provider names cannot hide a group or redirect its delay test',
    () {
      final parsed = parseProxies(
        {
          'Office': {
            'type': 'Selector',
            'all': ['HK'],
          },
        },
        {
          'A': {
            'proxies': [
              {'name': 'Office', 'type': 'Vless'},
              {'name': 'HK', 'type': 'Vless'},
            ],
          },
          'B': {
            'proxies': [
              {'name': 'HK', 'type': 'Trojan'},
            ],
          },
        },
        [],
      );
      expect(parsed.groups.single.name, 'Office');
      expect(isLatencyTestable(parsed.groups.single.nodes.single), isFalse);
      expect(parsed.outboundTypes[('A', 'HK')], 'Vless');
      expect(parsed.outboundTypes[('B', 'HK')], 'Trojan');
    },
  );

  test(
    'live IDs keep resolved routes across reloads but unknowns can resolve',
    () {
      final types = <(String, String), String>{};
      final feed = ConnectionFeed(
        apiProvider: () => null,
        outboundTypes: () => types,
        onToast: (_) {},
      );
      addTearDown(feed.dispose);
      void poll(List<String> ids) => feed.accept({
        'connections': [
          for (final id in ids)
            {
              'id': id,
              'chains': ['Office'],
            },
        ],
      });
      poll(['old']);
      expect(feed.visible.single.route, ConnectionRoute.proxy);
      types[('', 'Office')] = 'Direct';
      poll(['old']);
      expect(feed.visible.single.route, ConnectionRoute.direct);
      types[('', 'Office')] = 'Reject';
      poll(['old', 'rejected']);
      expect(feed.visible.single.id, 'old');
      expect(feed.visible.single.route, ConnectionRoute.direct);
      types[('', 'Office')] = 'Vless';
      poll(['old', 'new']);
      expect(
        {for (final item in feed.visible) item.id: item.route},
        {'old': ConnectionRoute.direct, 'new': ConnectionRoute.proxy},
      );
      poll([]);
      poll(['old']);
      expect(feed.visible.single.route, ConnectionRoute.proxy);
      feed.reset();
      types[('', 'Office')] = 'Reject';
      poll(['old']);
      expect(feed.visible, isEmpty);
    },
  );

  test('connection changes only invalidate the feed and changed counts', () {
    final c = AppController();
    addTearDown(c.dispose);
    var shell = 0;
    var counts = 0;
    var events = 0;
    c.addListener(() => shell++);
    final feed = c.connections;
    feed.count.addListener(() => counts++);
    feed.addListener(() => events++);
    feed.accept(_sample());
    final first = feed.visible;
    feed.accept(_sample());
    expect(identical(feed.visible, first), isTrue);
    feed.accept(_sample(network: 'udp'));
    expect(feed.visible.first.network, 'UDP');
    expect(counts, 1);
    feed.accept(_sample(newer: true));
    expect(feed.visible.first.id, 'later');
    expect(events, 3);
    expect(counts, 2);
    expect(shell, 0);
  });

  for (final mobile in [false, true]) {
    testWidgets(
      'a refresh never redirects a pending disconnect tap (mobile=$mobile)',
      (tester) async {
        final c = _TrackingController()
          ..activeTab = 'connections'
          ..connections.accept(_sample());
        addTearDown(c.dispose);
        if (mobile) c.toggleMobileSearch();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildCxTheme(dark: false),
            home: AppScope(
              controller: c,
              child: Material(child: ConnectionsView(isMobile: mobile)),
            ),
          ),
        );
        final disconnect = find.byTooltip(mobile ? '断开' : '断开连接');
        final gesture = await tester.startGesture(
          tester.getCenter(disconnect.first),
        );
        await tester.pump();
        c.connections.accept(_sample(newer: true));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(c.closed, isNot(contains('later')));
        await tester.tap(disconnect.first);
        await tester.pumpAndSettle();
        expect(c.closed.last, 'later');
      },
    );

    for (final dark in [false, true]) {
      testWidgets('connections mobile=$mobile dark=$dark: filter and search', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(mobile ? 320 : 860, 660);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final c = AppController()
          ..activeTab = 'connections'
          ..connections.accept(_sample());
        addTearDown(c.dispose);
        if (mobile) c.toggleMobileSearch();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildCxTheme(dark: dark),
            home: AppScope(
              controller: c,
              child: Material(
                child: ConnectionsView(
                  isMobile: mobile,
                  onCloseMobileSearch: mobile ? () {} : null,
                ),
              ),
            ),
          ),
        );
        expect(find.text(mobile ? '筛选域名或节点' : '搜索域名或节点'), findsOneWidget);
        expect(find.text('Browser.exe'), findsNothing);
        expect(find.text('未知进程'), findsNothing);
        expect(find.text('↓ 12.5 MB / ↑ 128.0 KB'), findsNWidgets(2));
        final colors = dark ? CxColors.dark : CxColors.light;
        expect(find.text('TCP'), findsNWidgets(2));
        final host = find.text('proxy.test');
        final badge = find.descendant(
          of: find.byKey(const ValueKey('proxy.test')),
          matching: find.text('TCP'),
        );
        final container = find
            .ancestor(of: badge, matching: find.byType(Container))
            .first;
        expect(
          tester.getRect(host).left - tester.getRect(container).right,
          mobile ? 8 : 6,
        );
        expect(
          tester.getCenter(host).dy,
          closeTo(tester.getCenter(container).dy, 0.1),
        );
        expect(tester.widget<Text>(badge).style!.color, colors.text2);
        c.connections.accept(_sample(network: 'udp'));
        await tester.pump();
        expect(find.text('UDP'), findsNWidgets(2));
        expect(find.text('TCP'), findsNothing);
        for (final (label, background, foreground) in [
          ('HK-01', colors.accentSoft, colors.accent),
          ('DIRECT', colors.glassSubtle, colors.text2),
        ]) {
          final text = find.text(label);
          expect(tester.widget<Text>(text).style!.color, foreground);
          final badge = find
              .ancestor(of: text, matching: find.byType(Container))
              .first;
          final decoration =
              tester.widget<Container>(badge).decoration as BoxDecoration;
          expect(decoration.color, background);
          expect(decoration.borderRadius, BorderRadius.circular(6));
        }
        expect(find.text('·'), findsNothing);
        final tabs = mobile
            ? find.byType(CxChip)
            : find.byType(PillTabs<String>);
        Finder tab(String label) =>
            find.descendant(of: tabs, matching: find.text(label));
        Future<void> filter(String label) async {
          await tester.ensureVisible(tab(label));
          await tester.tap(tab(label));
          await tester.pumpAndSettle();
        }

        final count = mobile ? '全部 2' : '全部 (2)';
        expect(tab(count), findsOneWidget);
        expect(find.text('拦截'), findsNothing);
        expect(find.text('block.test'), findsNothing);
        expect(find.text('drop.test'), findsNothing);
        await filter('直连');
        expect(find.text('direct.test'), findsOneWidget);
        expect(find.text('proxy.test'), findsNothing);
        await filter('代理');
        expect(find.text('proxy.test'), findsOneWidget);
        expect(find.text('direct.test'), findsNothing);
        await filter(count);
        await tester.enterText(find.byType(TextField), 'hk-01');
        await tester.pumpAndSettle();
        expect(find.text('proxy.test'), findsOneWidget);
        expect(find.text('direct.test'), findsNothing);
        expect(c.settings.mode, 'rule');
        expect(tester.takeException(), isNull);
      });
    }
  }
}
