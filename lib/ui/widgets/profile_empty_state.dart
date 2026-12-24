import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/cx_theme.dart';
import 'common.dart';

class ProfileEmptyState extends StatelessWidget {
  const ProfileEmptyState.profiles({
    super.key,
    required this.isMobile,
    required this.onAdd,
    this.tablet = false,
  }) : _proxies = false;

  const ProfileEmptyState.proxies({
    super.key,
    required this.isMobile,
    required this.onAdd,
  }) : _proxies = true,
       tablet = false;

  final bool isMobile;
  final bool tablet;
  final bool _proxies;
  final VoidCallback onAdd;

  String get _message {
    if (_proxies) return '请先添加订阅链接或本地配置文件';
    return isMobile ? '导入订阅链接或本地文件即可开始使用' : '导入订阅链接或本地配置文件即可开始使用';
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final buttonHeight = _proxies ? 34.0 : 36.0;
    final touchPadding = tablet
        ? (kMinInteractiveDimension - buttonHeight) / 2
        : 0.0;
    final (horizontal, vertical) = switch ((isMobile, _proxies)) {
      (true, _) => (24.0, 48.0),
      (false, true) => (32.0, 40.0),
      (false, false) => (24.0, 56.0),
    };
    final card = GlassCard(
      padding: EdgeInsets.fromLTRB(
        horizontal,
        vertical,
        horizontal,
        vertical - touchPadding,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: cx.glassSubtle,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(
              _proxies ? LucideIcons.globe : LucideIcons.folderOpen,
              size: 24,
              color: cx.text3,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            _proxies ? '暂无节点' : '还没有配置文件',
            style: context.text(size: 14, weight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(
            _message,
            textAlign: TextAlign.center,
            style: context.text(size: 12, color: cx.text3, height: 1.4),
          ),
          SizedBox(height: (_proxies ? 12 : 14) - touchPadding),
          PrimaryButton(
            label: '添加配置',
            icon: LucideIcons.plus,
            height: buttonHeight,
            touchPadding: touchPadding,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            onTap: onAdd,
          ),
        ],
      ),
    );

    // The wide profiles grid already scrolls with its header.
    if (!isMobile && !_proxies) return card;
    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: isMobile
            ? const EdgeInsets.fromLTRB(16, 0, 16, 16)
            : const EdgeInsets.all(20),
        child: SizedBox(width: isMobile ? double.infinity : 384, child: card),
      ),
    );
  }
}
