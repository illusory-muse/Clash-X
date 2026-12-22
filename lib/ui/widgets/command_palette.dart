import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart' show routingModes;
import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../views/profiles_view.dart'
    show showAddProfileModal, showEditProfileModal;
import 'buttons.dart';
import 'navigation.dart';

class _PaletteCommand {
  _PaletteCommand(this.label, this.tag, this.run);
  final String label;
  final String tag;
  final VoidCallback run;
}

class CommandPaletteDialog extends StatefulWidget {
  const CommandPaletteDialog({
    super.key,
    required this.controller,
    required this.hostContext,
  });

  final AppController controller;
  final BuildContext hostContext;

  @override
  State<CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<CommandPaletteDialog> {
  final TextEditingController _input = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  List<_PaletteCommand> _commands() {
    final c = widget.controller;
    if (!c.supportsProfiles) return [];
    final host = widget.hostContext;
    final list = <_PaletteCommand>[];

    if (!c.isWeb) {
      list.add(
        _PaletteCommand(
          c.proxyMasterOn
              ? (c.isAndroid ? '断开 VPN' : '关闭代理')
              : (c.isAndroid ? '连接 VPN' : '开启代理'),
          '核心',
          c.togglePower,
        ),
      );
    }
    if (c.supportsTun) {
      list.add(
        _PaletteCommand(
          '${c.tunActive ? '关闭' : '开启'} 虚拟网卡 (TUN)',
          '核心',
          () => c.setTun(!c.tunActive),
        ),
      );
    }
    if (c.supportsSystemProxy) {
      list.add(
        _PaletteCommand(
          '${c.systemProxyActive ? '关闭' : '开启'} 系统代理',
          '核心',
          () => c.setSystemProxy(!c.systemProxyActive),
        ),
      );
    }
    for (final mode in routingModes.entries) {
      list.add(
        _PaletteCommand('切换为${mode.value}模式', '模式', () => c.setMode(mode.key)),
      );
    }
    list.addAll([
      _PaletteCommand('检查出口 IP', '核心', () => c.checkExitIp()),
      if (c.activeProfileOrNull != null) ...[
        _PaletteCommand(
          '编辑配置',
          '配置',
          () => showEditProfileModal(host, c, c.activeProfile),
        ),
        _PaletteCommand(
          '预览配置',
          '配置',
          () => c.previewProfile(c.activeProfile.id),
        ),
        if (c.activeProfile.isSubscription)
          _PaletteCommand(
            '更新当前订阅',
            '配置',
            () => c.updateProfile(c.activeProfile.id),
          ),
      ],
      _PaletteCommand('添加订阅...', '配置', () => showAddProfileModal(host, c)),
      for (final (tab, label, _) in wideNavigation)
        _PaletteCommand('前往 $label', '导航', () => c.setTab(tab)),
      _PaletteCommand('切换 浅色 / 深色外观', '外观', c.toggleTheme),
    ]);
    return list;
  }

  List<_PaletteCommand> _filtered() {
    final q = _query.trim().toLowerCase();
    final cmds = _commands();
    if (q.isEmpty) return cmds;
    return cmds
        .where(
          (cmd) =>
              cmd.label.toLowerCase().contains(q) ||
              cmd.tag.toLowerCase().contains(q),
        )
        .toList();
  }

  void _execute(_PaletteCommand cmd) {
    final c = widget.controller;
    final host = widget.hostContext;
    Navigator.of(context).pop();
    Future<void>.microtask(() {
      if (host.mounted && c.supportsProfiles) cmd.run();
    });
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final results = _filtered();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
          child: Row(
            children: [
              Icon(LucideIcons.search, size: 16, color: cx.text3),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _input,
                  autofocus: true,
                  cursorColor: cx.accent,
                  style: context.text(size: 13, weight: FontWeight.w500),
                  onChanged: (v) => setState(() => _query = v),
                  onSubmitted: (_) {
                    if (results.isNotEmpty) _execute(results.first);
                  },
                  decoration: InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    hintText: '切换 TUN、系统代理、节点、或编辑配置...',
                    hintStyle: context.text(size: 13, color: cx.text3),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => Navigator.of(context).pop(),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: cx.glassSubtle,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'ESC',
                    style: context.text(size: 11, color: cx.text3, mono: true),
                  ),
                ),
              ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: cx.borderSoft),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 312),
          child: results.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    '无匹配命令',
                    style: context.text(size: 12, color: cx.text3),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(6),
                  child: Column(
                    children: [
                      for (final cmd in results)
                        _PaletteRow(command: cmd, onTap: () => _execute(cmd)),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

class _PaletteRow extends StatelessWidget {
  const _PaletteRow({required this.command, required this.onTap});

  final _PaletteCommand command;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return HoverRegion(
      onTap: onTap,
      builder: (context, hover) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: hover ? cx.accent.withValues(alpha: 0.09) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                command.label,
                style: context.text(size: 12, weight: FontWeight.w500),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: cx.glassSubtle,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                command.tag,
                style: context.text(size: 11, color: cx.text3),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
