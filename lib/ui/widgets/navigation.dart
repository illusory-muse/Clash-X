import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

const IconData cxIconControl = LucideIcons.slidersHorizontal;
const IconData cxIconProxies = LucideIcons.globe;
const IconData cxIconProfiles = LucideIcons.fileCode2;
const IconData cxIconConnections = LucideIcons.arrowLeftRight;
const IconData cxIconLogs = LucideIcons.terminal;
const IconData cxIconHome = LucideIcons.house;
const IconData cxIconTools = LucideIcons.layoutGrid;

const wideNavigation = [
  ('control', '控制', cxIconControl),
  ('proxies', '节点', cxIconProxies),
  ('profiles', '配置', cxIconProfiles),
  ('connections', '连接', cxIconConnections),
  ('logs', '日志', cxIconLogs),
];

/// Bottom offset for mobile FABs inside the body area, which already ends
/// above the floating bottom navigation bar.
const double mobileFabBottom = 12;
