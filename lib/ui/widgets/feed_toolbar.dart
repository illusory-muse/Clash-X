import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/cx_theme.dart';
import 'common.dart';

/// Filters and navigation stay in place as the keyboard covers the panel.
/// Only the results viewport needs to end above it, including empty results.
class FeedLayout extends StatelessWidget {
  const FeedLayout({
    super.key,
    required this.isMobile,
    required this.toolbar,
    required this.child,
    this.code = false,
  });

  final bool isMobile;
  final Widget toolbar;
  final Widget child;
  final bool code;

  @override
  Widget build(BuildContext context) {
    final padding = isMobile
        ? const EdgeInsets.fromLTRB(16, 4, 16, 8)
        : EdgeInsets.fromLTRB(20, 20, 20, code ? 20 : 24);
    final results = Padding(
      padding: EdgeInsets.only(
        bottom: mobileKeyboardInset(context, pageMargin: padding.bottom),
      ),
      child: child,
    );
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: isMobile ? 12 : 14,
        children: [
          toolbar,
          Expanded(
            child: code && !isMobile
                ? Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: context.cx.codeBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.08),
                      ),
                    ),
                    child: results,
                  )
                : GlassCard.list(child: results),
          ),
        ],
      ),
    );
  }
}

/// Shared fixed filters and search for the connections and log feeds.
class FeedToolbar extends StatelessWidget {
  const FeedToolbar({
    super.key,
    required this.isMobile,
    required this.filters,
    required this.filter,
    required this.onFilter,
    required this.search,
    required this.hint,
    required this.onSearch,
    required this.onClear,
    this.onCloseMobileSearch,
  });

  final bool isMobile;
  final List<SegItem<String>> filters;
  final String filter;
  final ValueChanged<String> onFilter;
  final String search;
  final String hint;
  final ValueChanged<String> onSearch;
  final VoidCallback? onClear;
  final VoidCallback? onCloseMobileSearch;

  @override
  Widget build(BuildContext context) {
    final tabs = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.only(bottom: isMobile ? 2 : 0),
      child: isMobile
          ? Row(
              spacing: 8,
              children: [
                for (final item in filters)
                  CxChip(
                    label: item.label,
                    selected: filter == item.value,
                    onTap: () => onFilter(item.value),
                  ),
              ],
            )
          : PillTabs<String>(
              value: filter,
              onChanged: onFilter,
              items: filters,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            ),
    );
    if (isMobile) {
      return MobileSearchToolbar(
        tabs: tabs,
        value: search,
        hint: hint,
        onChanged: onSearch,
        onCancel: onCloseMobileSearch,
      );
    }
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        tabs,
        DesktopSearchActions(
          value: search,
          hint: hint,
          onChanged: onSearch,
          action: SoftButton(
            label: '清空',
            icon: LucideIcons.trash2,
            onTap: onClear,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            iconGap: 4,
            textWeight: FontWeight.w400,
            textHeight: 16 / 12,
          ),
        ),
      ],
    );
  }
}
