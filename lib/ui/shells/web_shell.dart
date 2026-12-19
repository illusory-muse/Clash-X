import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../views/connections_view.dart';
import '../views/control_view.dart';
import '../views/logs_view.dart';
import '../views/profiles/profile_editor_view.dart';
import '../views/profiles_view.dart';
import '../views/proxies_view.dart';
import '../widgets/common.dart';

class WebShell extends StatelessWidget {
  const WebShell({
    super.key,
    required this.controller,
    required this.onOpenCommandPalette,
  });

  final AppController controller;
  final VoidCallback onOpenCommandPalette;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final connected = c.running;
    return Column(
      children: [
        GlassBlur(
          color: context.cx.glassTopbar,
          blur: 26,
          child: Container(
            height: 48,
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: context.cx.glassSubtle, width: 1),
              ),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1120),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [context.cx.accent, context.cx.accent2],
                    ),
                  ),
                  child: Text(
                    'X',
                    style: context.text(
                      size: 11,
                      weight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Clash-X',
                  style: context.text(size: 12, weight: FontWeight.w600),
                ),
                if (connected) ...[
                  const SizedBox(width: 18),
                  _WebNavItem(
                    icon: cxIconControl,
                    label: '控制',
                    active: c.activeTab == 'control',
                    onTap: () => c.setTab('control'),
                  ),
                  const SizedBox(width: 4),
                  _WebNavItem(
                    icon: cxIconProxies,
                    label: '节点',
                    active: c.activeTab == 'proxies',
                    onTap: () => c.setTab('proxies'),
                  ),
                  const SizedBox(width: 4),
                  _WebNavItem(
                    icon: cxIconProfiles,
                    label: '配置',
                    active: c.activeTab == 'profiles',
                    onTap: () => c.setTab('profiles'),
                  ),
                  const SizedBox(width: 4),
                  _WebNavItem(
                    icon: cxIconConnections,
                    label: '连接',
                    active: c.activeTab == 'connections',
                    onTap: () => c.setTab('connections'),
                  ),
                  const SizedBox(width: 4),
                  _WebNavItem(
                    icon: cxIconLogs,
                    label: '日志',
                    active: c.activeTab == 'logs',
                    onTap: () => c.setTab('logs'),
                  ),
                ],
                const Spacer(),
                StatusOrb(on: connected, size: 7),
                const SizedBox(width: 10),
                SoftIconButton(
                  icon: c.settings.darkMode
                      ? LucideIcons.sun
                      : LucideIcons.moon,
                  size: 28,
                  iconSize: 14,
                  radius: 999,
                  bg: context.cx.glassSubtle,
                  tooltip: c.settings.darkMode ? '切换为浅色外观' : '切换为深色外观',
                  onTap: c.toggleTheme,
                ),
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
                            size: 10,
                            color: context.cx.text3,
                            mono: true,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: !connected
              ? _WebGate(controller: c)
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: SizedBox.expand(child: _animatedView(context, c)),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _animatedView(BuildContext context, AppController c) {
    final editingId = c.editingProfileId;
    final editing =
        c.activeTab == 'profiles' &&
        editingId != null &&
        c.profiles.isNotEmpty;
    final Profile? editingProfile = editing
        ? c.profiles.firstWhere(
            (p) => p.id == editingId,
            orElse: () => c.profiles.first,
          )
        : null;
    return CxSlideOverlay(
      overlayKey: editingProfile == null
          ? null
          : '${editingProfile.id}:${c.editingOverride}',
      overlay: editingProfile == null
          ? null
          : GlassBlur(
              color: context.cx.glassContent,
              blur: 22,
              child: ProfileEditorView(
                key: ValueKey(
                  '${editingProfile.id}_${c.editingOverride}',
                ),
                controller: c,
                profile: editingProfile,
                isOverride: c.editingOverride,
                isMobile: false,
              ),
            ),
      child: _view(c),
    );
  }

  Widget _view(AppController c) {
    switch (c.activeTab) {
      case 'proxies':
        return const ProxiesView(isMobile: false);
      case 'profiles':
        return const ProfilesView(isMobile: false);
      case 'connections':
        return const ConnectionsView(isMobile: false);
      case 'logs':
        return const LogsView(isMobile: false);
      case 'control':
      default:
        return ControlView(controller: c, isMobile: false);
    }
  }
}

class _WebNavItem extends StatefulWidget {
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
  State<_WebNavItem> createState() => _WebNavItemState();
}

class _WebNavItemState extends State<_WebNavItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final active = widget.active;
    final fg = active ? cx.accent : (_hover ? cx.text1 : cx.text2);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            color: active
                ? cx.accentSoft
                : (_hover
                    ? cx.glassSubtle
                    : cx.accentSoft.withValues(alpha: 0)),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(widget.icon, size: 14, color: fg),
              const SizedBox(width: 6),
              Text(
                widget.label,
                style: context.text(
                  size: 12,
                  weight: active ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WebGate extends StatelessWidget {
  const _WebGate({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = controller;
    final needsLogin = c.webNeedsLogin;
    final busy = c.connecting;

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
                ? '请打开 clashx-core web 启动日志中的“登录链接”。\n打开后浏览器会自动完成登录，再返回这里即可使用。'
                : (c.coreError ?? '请确认 clashx-core web 服务正在运行。'),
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
            style: context.text(size: 10.5, color: cx.text3),
          ),
        ],
      );
    }

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: GlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
            child: body,
          ),
        ),
      ),
    );
  }
}
