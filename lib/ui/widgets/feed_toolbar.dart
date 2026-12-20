import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'common.dart';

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
  final VoidCallback onClear;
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
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 274),
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: SizedBox(
                  height: 34,
                  child: CxSearchField(
                    value: search,
                    hint: hint,
                    onChanged: onSearch,
                  ),
                ),
              ),
              SoftButton(label: '清空', icon: LucideIcons.trash2, onTap: onClear),
            ],
          ),
        ),
      ],
    );
  }
}
