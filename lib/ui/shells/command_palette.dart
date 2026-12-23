import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart' show Profile, routingModes;
import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../views/profiles/add_profile_modal.dart';
import '../views/profiles/edit_profile_modal.dart';
import '../views/profiles/profile_editor_dismissal.dart';
import '../widgets/buttons.dart';
import '../widgets/navigation.dart';
import 'shell_page.dart';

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
  late final ProfileEditSession? _editor;
  late final Profile? _profile;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _editor = widget.controller.editorSession;
    _profile = widget.controller.activeProfileOrNull;
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  bool _sameProfile(Profile? current) {
    final opened = _profile;
    // A reconnect decodes new objects even if the server entry hasn't changed.
    return identical(current, opened) ||
        current != null &&
            opened != null &&
            current.id == opened.id &&
            current.updatedAt == opened.updatedAt &&
            current.name == opened.name &&
            current.url == opened.url &&
            current.rawYaml == opened.rawYaml;
  }

  List<_PaletteCommand> _commands() {
    final c = widget.controller;
    if (!c.supportsProfiles) return [];
    final host = widget.hostContext;
    final profile = _profile;
    bool currentProfile() =>
        c.supportsProfiles && _sameProfile(c.activeProfileOrNull);
    // Capture the action shown on screen, including its direction. A state
    // change while the route closes must never reverse the requested switch.
    final power = c.powerAction;
    final enableTun = !c.tunActive;
    final enableProxy = !c.systemProxyActive;
    return [
      if (c.canTogglePower)
        _PaletteCommand(power, '核心', () {
          if (power == c.powerAction) c.togglePower();
        }),
      if (c.recoveryNotice case final notice?)
        _PaletteCommand(notice.action, '核心', notice.retry),
      if (c.canSetTun)
        _PaletteCommand(
          '${enableTun ? '开启' : '关闭'} 虚拟网卡 (TUN)',
          '核心',
          () => c.setTun(enableTun),
        ),
      if (c.canSetSystemProxy)
        _PaletteCommand(
          '${enableProxy ? '开启' : '关闭'} 系统代理',
          '核心',
          () => c.setSystemProxy(enableProxy),
        ),
      if (c.canSetMode)
        for (final mode in routingModes.entries)
          _PaletteCommand(
            '切换为${mode.value}模式',
            '模式',
            () => c.setMode(mode.key),
          ),
      if (c.canCheckExit) _PaletteCommand('检查出口 IP', '核心', c.checkExitIp),
      if (profile != null) ...[
        _PaletteCommand(
          '编辑配置',
          '配置',
          () => showEditProfileModal(host, c, profile),
        ),
        _PaletteCommand(
          '预览配置',
          '配置',
          () => dismissProfileEditor(
            host,
            c,
            _editor,
            canProceed: currentProfile,
            afterClose: () => c.previewProfile(profile.id),
          ),
        ),
        if (c.canUpdateProfile(profile))
          _PaletteCommand('更新当前订阅', '配置', () => c.updateProfile(profile.id)),
      ],
      _PaletteCommand('添加订阅...', '配置', () => showAddProfileModal(host, c)),
      for (final page in [
        ...ShellPage.wideTabs,
        if (c.isAndroid) ShellPage.perapp,
      ])
        _PaletteCommand(
          '前往 ${page.label}',
          '导航',
          () => selectTab(host, c, page.name),
        ),
      _PaletteCommand('切换 浅色 / 深色外观', '外观', c.toggleTheme),
      if (c.isDesktopNative)
        _PaletteCommand(
          '退出 Clash-X',
          '应用',
          () => const DesktopWindowRequest.quit().dispatch(host),
        ),
    ];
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
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    final c = widget.controller;
    final host = widget.hostContext;
    Navigator.of(context).pop();
    // Never retarget a command to a different editor or to a newly selected
    // profile while the palette was open (or while its route was popping).
    Future<void>.microtask(() {
      if (!host.mounted ||
          !isEditorHostCurrent(host, c) ||
          !c.supportsProfiles ||
          _editor != c.editorSession ||
          _editor?.saving == true ||
          !_sameProfile(c.activeProfileOrNull)) {
        return;
      }
      cmd.run();
    });
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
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
                    // The IME can submit before the latest query is painted.
                    final current = _filtered();
                    if (current.isNotEmpty) _execute(current.first);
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
                onTap: () {
                  if (ModalRoute.isCurrentOf(context) == true) {
                    Navigator.of(context).pop();
                  }
                },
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
          child: ListenableBuilder(
            listenable: widget.controller,
            builder: (context, _) {
              final results = _filtered();
              if (results.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    '无匹配命令',
                    style: context.text(size: 12, color: cx.text3),
                  ),
                );
              }
              return SingleChildScrollView(
                padding: const EdgeInsets.all(6),
                child: Column(
                  children: [
                    for (final cmd in results)
                      _PaletteRow(command: cmd, onTap: () => _execute(cmd)),
                  ],
                ),
              );
            },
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
