part of 'per_app_view.dart';

class _PerAppMobile extends StatelessWidget {
  const _PerAppMobile({required this.apps, required this.height});

  final PerAppProxy apps;
  final double height;

  @override
  Widget build(BuildContext context) {
    final short = height < 320;
    final cx = context.cx;
    final mode = apps.mode;
    final selected = apps.selected;
    final desc = switch (mode) {
      'all' => '所有应用均按当前出站规则分流',
      'whitelist' => '仅以下勾选的 ${selected.length} 个应用走代理',
      _ => '以下勾选的 ${selected.length} 个应用绕过代理',
    };

    // A floating or split-screen window can have very little height once
    // the keyboard opens. Keep the search and results reachable together.
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppleSegmented<String>(
            value: mode,
            height: 34,
            onChanged: apps.setMode,
            items: _modes,
          ),
          if (!short) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(desc, style: context.text(size: 11, color: cx.text3)),
            ),
          ],
          const SizedBox(height: 12),
          if (mode == 'all')
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 12),
                child: GlassCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 40,
                  ),
                  child: Column(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: cx.glassSubtle,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(
                          LucideIcons.layers,
                          size: 20,
                          color: cx.text3,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '全部应用模式',
                        style: context.text(size: 12, weight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '如需单独指定应用，请选择「白名单」或「黑名单」，勾选应用后点「保存」。',
                        textAlign: TextAlign.center,
                        style: context.text(
                          size: 11,
                          color: cx.text3,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else ...[
            _search(context, apps),
            const SizedBox(height: 12),
            Flexible(
              child: _results(
                context,
                apps,
                (matches) => _list(context, matches, selected),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _list(
    BuildContext context,
    List<InstalledApp> matches,
    Set<String> selected,
  ) {
    final cx = context.cx;
    return GlassCard.list(
      child: ListView.builder(
        key: ValueKey((apps.mode, apps.search)),
        shrinkWrap: true,
        primary: false,
        padding: EdgeInsets.only(
          bottom: mobileKeyboardInset(context, pageMargin: 12),
        ),
        physics: const ClampingScrollPhysics(),
        itemCount: matches.length,
        itemBuilder: (_, i) {
          final app = matches[i];
          final checked = selected.contains(app.packageName);
          return Semantics(
            key: ValueKey(app.packageName),
            checked: checked,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => apps.toggle(app.packageName),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  border: i == 0
                      ? null
                      : Border(top: BorderSide(color: cx.borderSoft)),
                ),
                child: _AppRow(app: app, selected: checked),
              ),
            ),
          );
        },
      ),
    );
  }
}
