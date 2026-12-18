import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../views/connections_view.dart';
import '../views/control_view.dart';
import '../views/logs_view.dart';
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
    return Column(
      children: [
        GlassBlur(
          color: context.cx.glassTopbar,
          blur: 26,
          child: Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: context.cx.borderSoft, width: 1),
              ),
            ),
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
                Text('Clash-X', style: context.text(size: 12, weight: FontWeight.w600)),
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
                const Spacer(),
                StatusOrb(on: c.running, size: 7),
                const SizedBox(width: 10),
                SoftIconButton(
                  icon: c.settings.darkMode ? LucideIcons.sun : LucideIcons.moon,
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
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                        decoration: BoxDecoration(
                          color: context.cx.glassSubtle,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Ctrl K',
                          style: context.text(size: 10, color: context.cx.text3, mono: true),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                const _BackendMenuButton(),
              ],
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: SizedBox.expand(child: _view(c)),
            ),
          ),
        ),
      ],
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
                : (_hover ? cx.glassSubtle : Colors.transparent),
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

class _BackendMenuButton extends StatefulWidget {
  const _BackendMenuButton();

  @override
  State<_BackendMenuButton> createState() => _BackendMenuButtonState();
}

class _BackendMenuButtonState extends State<_BackendMenuButton> {
  final OverlayPortalController _portal = OverlayPortalController();
  final LayerLink _link = LayerLink();
  bool _hover = false;

  void _toggle() {
    if (_portal.isShowing) {
      _portal.hide();
    } else {
      _portal.show();
    }
    setState(() {});
  }

  void _hide() {
    if (_portal.isShowing) {
      _portal.hide();
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final backend = c.activeBackend;
    final label = backend == null ? '选择后端' : '${backend.name} (${_hostOf(backend)})';

    final overlay = Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _hide,
          ),
        ),
        CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: Alignment.bottomRight,
          followerAnchor: Alignment.topRight,
          offset: const Offset(0, 8),
          child: Material(
              color: Colors.transparent,
              child: Container(
                width: 280,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: cx.isDark ? const Color(0xFF242834) : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: cx.borderSoft),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: cx.isDark ? 0.55 : 0.16),
                      blurRadius: 30,
                      spreadRadius: -6,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final b in c.settings.backends)
                      _BackendMenuItem(
                        title: b.name,
                        subtitle: _hostOf(b),
                        trailing: b.id == c.settings.activeBackendId && c.running
                            ? Icon(LucideIcons.check, size: 14, color: cx.accent)
                            : null,
                        selected: b.id == c.settings.activeBackendId,
                        onTap: () {
                          _hide();
                          c.selectBackend(b.id);
                        },
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Divider(height: 1, color: cx.borderSoft),
                    ),
                    _BackendMenuItem(
                      title: c.connecting ? '正在连接后端...' : '管理后端...',
                      icon: LucideIcons.server,
                      subtitle: '添加、编辑或删除远程 Mihomo 控制器',
                      onTap: () {
                        _hide();
                        showBackendManagerDialog(context, c);
                      },
                    ),
                  ],
                ),
              ),
            ),
        ),
      ],
    );

    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (_) => overlay,
      child: CompositedTransformTarget(
        link: _link,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggle,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: cx.glassCard,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _hover || _portal.isShowing ? cx.borderStrong : cx.borderSoft,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (c.connecting)
                    const SizedBox(
                      width: 11,
                      height: 11,
                      child: CircularProgressIndicator(strokeWidth: 1.6),
                    )
                  else
                    Icon(LucideIcons.server, size: 13, color: cx.text2),
                  const SizedBox(width: 7),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 230),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text(size: 12, weight: FontWeight.w500, mono: true),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(LucideIcons.chevronDown, size: 13, color: cx.text3),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _hostOf(RemoteBackend b) {
    final uri = Uri.tryParse(b.normalizedUrl);
    if (uri == null || uri.host.isEmpty) return b.normalizedUrl;
    return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  }
}

class _BackendMenuItem extends StatefulWidget {
  const _BackendMenuItem({
    required this.title,
    required this.onTap,
    this.subtitle,
    this.icon,
    this.trailing,
    this.selected = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_BackendMenuItem> createState() => _BackendMenuItemState();
}

class _BackendMenuItemState extends State<_BackendMenuItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: _hover
                ? cx.accent.withValues(alpha: 0.09)
                : (widget.selected ? cx.accentSoft.withValues(alpha: 0.55) : Colors.transparent),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 14, color: cx.text2),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text(size: 12, weight: FontWeight.w500),
                    ),
                    if (widget.subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        widget.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.text(size: 10, color: cx.text3, mono: true),
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.trailing != null) widget.trailing!,
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showBackendManagerDialog(BuildContext context, AppController controller) {
  return showGlassDialog<void>(
    context: context,
    maxWidth: 470,
    builder: (_) => _BackendManagerDialog(controller: controller),
  );
}

class _BackendManagerDialog extends StatefulWidget {
  const _BackendManagerDialog({required this.controller});

  final AppController controller;

  @override
  State<_BackendManagerDialog> createState() => _BackendManagerDialogState();
}

class _BackendManagerDialogState extends State<_BackendManagerDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _url = TextEditingController();
  final TextEditingController _secret = TextEditingController();
  String? _editingId;
  bool _formOpen = false;
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _secret.dispose();
    super.dispose();
  }

  void _openAdd() {
    setState(() {
      _editingId = null;
      _formOpen = true;
      _error = null;
      _name.text = '';
      _url.text = 'http://';
      _secret.text = '';
    });
  }

  void _openEdit(RemoteBackend b) {
    setState(() {
      _editingId = b.id;
      _formOpen = true;
      _error = null;
      _name.text = b.name;
      _url.text = b.url;
      _secret.text = b.secret;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final c = widget.controller;
    final rawUrl = _url.text.trim();
    final parsed = Uri.tryParse(rawUrl.contains('://') ? rawUrl : 'http://$rawUrl');
    if (rawUrl.isEmpty || parsed == null || parsed.host.isEmpty) {
      setState(() => _error = '请输入有效的后端地址，例如 http://192.168.3.12:9090');
      return;
    }
    final isNew = _editingId == null;
    final backend = RemoteBackend(
      id: _editingId ?? 'b_${DateTime.now().millisecondsSinceEpoch}',
      name: _name.text.trim().isEmpty ? parsed.host : _name.text.trim(),
      url: rawUrl,
      secret: _secret.text.trim(),
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await c.saveBackend(backend);
      if (isNew) {
        await c.selectBackend(backend.id);
      } else if (c.settings.activeBackendId == backend.id) {
        c.selectBackend(backend.id);
      }
      if (!mounted) return;
      setState(() {
        _formOpen = false;
        _editingId = null;
        _saving = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (_formOpen) ...[
                SoftIconButton(
                  icon: LucideIcons.arrowLeft,
                  size: 26,
                  iconSize: 14,
                  bg: Colors.transparent,
                  onTap: _saving ? null : () => setState(() => _formOpen = false),
                ),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Text(
                  _formOpen ? (_editingId == null ? '添加后端' : '编辑后端') : '后端管理',
                  style: context.text(size: 14, weight: FontWeight.w600),
                ),
              ),
              SoftIconButton(
                icon: LucideIcons.x,
                size: 26,
                iconSize: 14,
                bg: Colors.transparent,
                onTap: _saving ? null : () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (!_formOpen)
            ..._buildList(context, c)
          else
            ..._buildForm(context),
        ],
      ),
    );
  }

  List<Widget> _buildList(BuildContext context, AppController c) {
    final cx = context.cx;
    return [
      ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 380),
        child: SingleChildScrollView(
          child: Column(
            children: [
              for (final b in c.settings.backends)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: cx.glassSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: b.id == c.settings.activeBackendId
                          ? cx.accent
                          : cx.borderSoft,
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    b.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.text(size: 12, weight: FontWeight.w600),
                                  ),
                                ),
                                if (b.id == c.settings.activeBackendId) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                    decoration: BoxDecoration(
                                      color: cx.accentSoft,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '当前',
                                      style: context.text(size: 10, color: cx.accent, weight: FontWeight.w500),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              b.normalizedUrl,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.text(size: 11, color: cx.text3, mono: true),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (b.id != c.settings.activeBackendId)
                        SoftIconButton(
                          icon: LucideIcons.check,
                          size: 28,
                          iconSize: 14,
                          bg: cx.glassCard,
                          tooltip: '切换到此后端',
                          onTap: () => c.selectBackend(b.id),
                        ),
                      const SizedBox(width: 4),
                      SoftIconButton(
                        icon: LucideIcons.settings2,
                        size: 28,
                        iconSize: 14,
                        bg: cx.glassCard,
                        tooltip: '编辑',
                        onTap: () => _openEdit(b),
                      ),
                      const SizedBox(width: 4),
                      SoftIconButton(
                        icon: LucideIcons.trash2,
                        size: 28,
                        iconSize: 14,
                        bg: cx.glassCard,
                        tooltip: '删除',
                        danger: true,
                        onTap: () => c.deleteBackend(b.id),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerRight,
        child: PrimaryButton(
          label: '添加后端',
          icon: LucideIcons.plus,
          onTap: _openAdd,
        ),
      ),
    ];
  }

  List<Widget> _buildForm(BuildContext context) {
    final cx = context.cx;
    return [
      Text('名称', style: context.text(size: 12, weight: FontWeight.w500, color: cx.text2)),
      const SizedBox(height: 6),
      _ManagerInput(controller: _name, hint: '例如：NAS 软路由'),
      const SizedBox(height: 12),
      Text('控制器地址', style: context.text(size: 12, weight: FontWeight.w500, color: cx.text2)),
      const SizedBox(height: 6),
      _ManagerInput(controller: _url, hint: 'http://192.168.3.12:9090', mono: true),
      const SizedBox(height: 12),
      Text('密钥 Secret（可选）', style: context.text(size: 12, weight: FontWeight.w500, color: cx.text2)),
      const SizedBox(height: 6),
      _ManagerInput(controller: _secret, hint: 'external-controller 的 secret', mono: true),
      if (_error != null) ...[
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: cx.bad.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(_error!, style: context.text(size: 11, color: cx.bad)),
        ),
      ],
      const SizedBox(height: 16),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          SoftButton(
            label: '取消',
            bg: cx.glassSubtle,
            border: false,
            onTap: _saving ? null : () => setState(() => _formOpen = false),
          ),
          const SizedBox(width: 8),
          PrimaryButton(
            label: _saving ? '保存中...' : '保存',
            enabled: !_saving,
            onTap: _save,
          ),
        ],
      ),
    ];
  }
}

class _ManagerInput extends StatelessWidget {
  const _ManagerInput({
    required this.controller,
    required this.hint,
    this.mono = false,
  });

  final TextEditingController controller;
  final String hint;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return TextField(
      controller: controller,
      cursorColor: cx.accent,
      style: context.text(size: 13, mono: mono, weight: FontWeight.w500),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: cx.glassSubtle,
        hintText: hint,
        hintStyle: context.text(size: 12, color: cx.text3),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.borderSoft),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.accent, width: 1.2),
        ),
      ),
    );
  }
}
