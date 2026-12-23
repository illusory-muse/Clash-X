import 'package:flutter/material.dart';

import '../app_scope.dart';
import 'shell_page.dart';

/// The host owns editor presentation and native window behavior.
class WideContent extends StatelessWidget {
  const WideContent({super.key});

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    return ShellPage.fromTab(c.activeTab).content(c, isMobile: false);
  }
}
