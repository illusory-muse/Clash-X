import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../views/profiles_view.dart' show showAddProfileModal;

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
    final host = widget.hostContext;
    final list = <_PaletteCommand>[];

    if (!c.isWeb) {
      list.add(
        _PaletteCommand(
          c.running
              ? (c.isAndroid ? '断开 VPN' : '停止内核')
              : (c.isAndroid ? '连接 VPN' : '启动内核'),
          '核心',
          c.togglePower,
        ),
      );
    }
    if (c.supportsTun) {
      list.add(
        _PaletteCommand(
          '${c.settings.tunEnabled ? '关闭' : '开启'} 虚拟网卡 (TUN)',
          '核心',
          () => c.setTun(!c.settings.tunEnabled),
        ),
      );
    }
    if (c.supportsSystemProxy) {
      list.add(
        _PaletteCommand(
          '${c.settings.systemProxyEnabled ? '关闭' : '开启'} 系统代理',
          '核心',
          () => c.setSystemProxy(!c.settings.systemProxyEnabled),
        ),
      );
    }
    const modes = [('rule', '规则'), ('global', '全局'), ('direct', '直连')];
    for (final m in modes) {
      list.add(_PaletteCommand('切换为${m.$2}模式', '模式', () => c.setMode(m.$1)));
    }
    list.addAll([
      _PaletteCommand('检查出口 IP', '核心', () => c.checkExitIp()),
      if (c.activeProfileOrNull != null) ...[
        _PaletteCommand('编辑当前配置', '配置', () => c.openEditor(c.activeProfile.id)),
        _PaletteCommand(
          '编辑追加配置',
          '配置',
          () => c.openEditor(c.activeProfile.id, override: true),
        ),
        _PaletteCommand(
          '更新当前订阅',
          '配置',
          () => c.updateProfile(c.activeProfile.id),
        ),
      ],
      _PaletteCommand('添加订阅...', '配置', () => showAddProfileModal(host, c)),
      _PaletteCommand('前往 控制', '导航', () => c.setTab('control')),
      _PaletteCommand('前往 节点', '导航', () => c.setTab('proxies')),
      _PaletteCommand('前往 配置', '导航', () => c.setTab('profiles')),
      _PaletteCommand('前往 连接', '导航', () => c.setTab('connections')),
      _PaletteCommand('前往 日志', '导航', () => c.setTab('logs')),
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
    Navigator.of(context).pop();
    Future<void>.microtask(cmd.run);
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final results = _filtered();
    return Focus(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          Navigator.of(context).pop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Column(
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
                      style: context.text(
                        size: 10,
                        color: cx.text3,
                        mono: true,
                      ),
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
      ),
    );
  }
}

class _PaletteRow extends StatefulWidget {
  const _PaletteRow({required this.command, required this.onTap});

  final _PaletteCommand command;
  final VoidCallback onTap;

  @override
  State<_PaletteRow> createState() => _PaletteRowState();
}

class _PaletteRowState extends State<_PaletteRow> {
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
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: _hover
                ? cx.accent.withValues(alpha: 0.09)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.command.label,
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
                  widget.command.tag,
                  style: context.text(size: 10, color: cx.text3),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
