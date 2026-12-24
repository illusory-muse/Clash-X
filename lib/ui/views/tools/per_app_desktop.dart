part of 'per_app_view.dart';

class _PerAppDesktop extends StatelessWidget {
  const _PerAppDesktop({required this.apps, required this.height});

  final PerAppProxy apps;
  final double height;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    const touchPadding = SecondaryPageHeader.tabletPadding;
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    final short = height < 320 * scale.clamp(1.0, 1.5);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, short ? 4 : 20 - touchPadding, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SecondaryPageHeader(
            title: '分应用代理',
            onBack: () => Navigator.maybePop(context),
            touchPadding: touchPadding,
            action: PerAppSaveButton(apps: apps, isMobile: false),
          ),
          _toolbar(scale),
          if (apps.mode == 'all')
            Expanded(
              child: Center(
                child: Text(
                  '开启 VPN 后，所有应用按当前出站模式分流。',
                  textAlign: TextAlign.center,
                  style: context.text(size: 12, color: cx.text3),
                ),
              ),
            )
          else ...[
            SizedBox(height: short ? 2 : 6),
            Flexible(
              child: _results(
                context,
                apps,
                (matches) => _DesktopGrid(
                  matches: matches,
                  selected: apps.selected,
                  apps: apps,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _toolbar(double scale) {
    const segmentHeight = 28.0;
    const gap = 12.0;
    const controlWidth = 280.0;
    const minSearchWidth = 180.0;
    final tabsWidth = controlWidth * scale.clamp(1.0, 1.3);
    return LayoutBuilder(
      builder: (context, bounds) {
        final remaining = bounds.maxWidth - tabsWidth - gap;
        return Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: gap,
          children: [
            SizedBox(
              width: tabsWidth,
              child: AppleSegmented<String>(
                value: apps.mode,
                height: segmentHeight,
                touchPadding: (kMinInteractiveDimension - segmentHeight) / 2,
                onChanged: apps.setMode,
                items: _modes,
              ),
            ),
            if (apps.mode != 'all')
              SizedBox(
                width: remaining < minSearchWidth
                    ? bounds.maxWidth
                    : remaining.clamp(minSearchWidth, controlWidth),
                child: _search(context, apps),
              ),
          ],
        );
      },
    );
  }
}

class _DesktopGrid extends StatelessWidget {
  const _DesktopGrid({
    required this.matches,
    required this.selected,
    required this.apps,
  });

  final List<InstalledApp> matches;
  final Set<String> selected;
  final PerAppProxy apps;

  Widget _card(InstalledApp app) {
    final checked = selected.contains(app.packageName);
    return Semantics(
      key: ValueKey(app.packageName),
      checked: checked,
      child: Tooltip(
        message: '${app.name}\n${app.packageName}',
        excludeFromSemantics: true,
        child: GlassCard(
          active: checked,
          onTap: () => apps.toggle(app.packageName),
          child: _AppRow(app: app, selected: checked),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = matches.length;
    const gap = 12.0;
    const padding = EdgeInsets.fromLTRB(2, 4, 2, 20);
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = adaptiveColumnCount(
          width: constraints.maxWidth - padding.horizontal,
          minItemWidth: 236,
          gap: gap,
        );
        final rows = (count + columns - 1) ~/ columns;
        return AdaptiveGridScroll(
          key: ValueKey((apps.mode, apps.search)),
          columns: columns,
          rows: rows,
          gap: gap,
          insets: padding,
          builder: (controller) => ListView.separated(
            controller: controller,
            primary: false,
            padding: padding,
            itemCount: rows,
            separatorBuilder: (_, _) => const SizedBox(height: gap),
            itemBuilder: (context, row) {
              final start = row * columns;
              return Row(
                spacing: gap,
                children: [
                  for (var col = 0; col < columns; col++)
                    Expanded(
                      child: start + col < count
                          ? _card(matches[start + col])
                          : const SizedBox.shrink(),
                    ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
