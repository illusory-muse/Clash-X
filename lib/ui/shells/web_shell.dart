import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../app_scope.dart';
import '../widgets/app_logo.dart';
import '../views/profiles/profile_editor_dismissal.dart';
import '../views/profiles/web_profile_editor_modal.dart';
import '../widgets/common.dart';
import 'wide_content.dart';

class WebShell extends StatelessWidget {
  const WebShell({super.key, required this.onOpenCommandPalette});

  final VoidCallback onOpenCommandPalette;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final showWorkspace = c.supportsProfiles;
    final compact = MediaQuery.sizeOf(context).width < 720;
    late final nav = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        for (final (tab, label, icon) in wideNavigation)
          _WebNavItem(
            icon: icon,
            label: label,
            active: c.activeTab == tab,
            onTap: () => selectTab(context, c, tab),
          ),
      ],
    );
    final page = Column(
      children: [
        GlassBlur(
          color: context.cx.glassTopbar,
          blur: 26,
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: context.cx.glassSubtle)),
            ),
            alignment: Alignment.center,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: SizedBox(
                      height: 47,
                      child: Row(
                        children: [
                          const AppLogo(size: 24),
                          const SizedBox(width: 8),
                          Text(
                            'Clash-X',
                            style: context.text(weight: FontWeight.w600),
                          ),
                          if (showWorkspace && !compact) ...[
                            const SizedBox(width: 18),
                            Expanded(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: nav,
                              ),
                            ),
                          ] else
                            const Spacer(),
                          SizedBox(
                            width: 16,
                            child: Center(
                              child:
                                  c.webReconnecting || c.webSnapshotUnavailable
                                  ? Tooltip(
                                      message: c.webSnapshotUnavailable
                                          ? '运行状态未确认，已暂停更改，正在重新同步'
                                          : '正在自动重连，当前显示上次同步的数据，暂不可提交更改',
                                      child: Icon(
                                        LucideIcons.wifiOff,
                                        color: context.cx.warn,
                                        size: 16,
                                        semanticLabel: c.webSnapshotUnavailable
                                            ? '运行状态未确认'
                                            : '正在重连',
                                      ),
                                    )
                                  : StatusOrb(on: showWorkspace, size: 7),
                            ),
                          ),
                          const SizedBox(width: 10),
                          SoftIconButton(
                            icon: c.settings.darkMode
                                ? LucideIcons.sun
                                : LucideIcons.moon,
                            size: 28,
                            iconSize: 14,
                            radius: 999,
                            tooltip: c.settings.darkMode
                                ? '切换为浅色外观'
                                : '切换为深色外观',
                            onTap: c.toggleTheme,
                          ),
                          if (showWorkspace) ...[
                            const SizedBox(width: 8),
                            Tooltip(
                              message: '打开命令面板',
                              child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: onOpenCommandPalette,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: context.cx.glassSubtle,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      'Ctrl K',
                                      style: context.text(
                                        size: 11,
                                        color: context.cx.text3,
                                        mono: true,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (showWorkspace && compact)
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: nav,
                    ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: !showWorkspace
              ? _WebGate(controller: c)
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: const SizedBox.expand(
                      child: WideContent(modalEditor: true),
                    ),
                  ),
                ),
        ),
        if (showWorkspace)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 10),
            child: Tooltip(
              message: 'Mihomo 内核 ${c.coreVersion}',
              child: Text(
                formatMihomoVersion(c.coreVersion, withName: true),
                key: const ValueKey('web-mihomo-version'),
                style: context.text(
                  size: 11,
                  color: context.cx.text3,
                  mono: true,
                ),
              ),
            ),
          ),
      ],
    );
    final profile = c.editingProfile;
    final editor = c.editorSession;
    if (profile == null || editor == null) return page;
    return Stack(
      fit: StackFit.expand,
      children: [
        page,
        Positioned.fill(
          child: WebProfileEditorModal(
            key: ValueKey(editor),
            controller: c,
            profile: profile,
            session: editor,
          ),
        ),
      ],
    );
  }
}

class _WebNavItem extends StatelessWidget {
  const _WebNavItem({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverRegion(
    onTap: onTap,
    builder: (context, hover) {
      final cx = context.cx;
      final fg = active ? cx.accent : (hover ? cx.text1 : cx.text2);
      return AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? cx.accentSoft
              : (hover ? cx.glassSubtle : cx.accentSoft.withValues(alpha: 0)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 6),
            Text(
              label,
              style: context.text(
                size: 12,
                weight: active ? FontWeight.w600 : FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _WebGate extends StatelessWidget {
  const _WebGate({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = controller;
    final needsLogin = c.webNeedsLogin;
    final busy = !needsLogin && c.connecting && c.coreError == null;

    Widget body;
    if (busy) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: cx.accent,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '正在连接 Clash-X 服务...',
            style: context.text(size: 12, color: cx.text2),
          ),
        ],
      );
    } else {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: needsLogin
                  ? cx.accentSoft
                  : cx.bad.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Icon(
              needsLogin ? LucideIcons.lock : LucideIcons.serverOff,
              size: 26,
              color: needsLogin ? cx.accent : cx.bad,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            needsLogin ? '需要登录' : '无法连接到 Clash-X 服务',
            style: context.text(
              size: 16,
              weight: FontWeight.w700,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            needsLogin
                ? '请打开 clashx-web 启动日志中的“登录链接”。\n打开后浏览器会自动完成登录，再返回这里即可使用。'
                : (c.coreError ?? '请确认 clashx-web 服务正在运行。'),
            textAlign: TextAlign.center,
            style: context.text(size: 12, color: cx.text2, height: 1.6),
          ),
          if (needsLogin) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: cx.glassSubtle,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '示例：http://<主机地址>:8080/?token=<密钥>',
                style: context.text(size: 11, color: cx.text3, mono: true),
              ),
            ),
          ],
          const SizedBox(height: 18),
          PrimaryButton(
            label: '重新检测',
            icon: LucideIcons.refreshCw,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            onTap: c.reconnect,
          ),
          const SizedBox(height: 10),
          Text(
            '登录链接由服务端日志输出，浏览器不需要填写后端地址或密钥',
            textAlign: TextAlign.center,
            style: context.text(size: 11, color: cx.text3),
          ),
        ],
      );
    }

    final content = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: body,
    );
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: busy
            ? content
            : GlassCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 32,
                ),
                child: content,
              ),
      ),
    );
  }
}
