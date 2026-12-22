import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';
import '../views/connections_view.dart';
import '../app_scope.dart';
import '../views/control_view.dart';
import '../views/logs_view.dart';
import '../views/profiles/profile_editor_view.dart';
import '../views/profiles_view.dart';
import '../views/proxies_view.dart';
import '../widgets/common.dart';
import '../widgets/page_transitions.dart';

class WideContent extends StatelessWidget {
  const WideContent({super.key, this.modalEditor = false});

  final bool modalEditor;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final profile = c.editingProfile;
    final editor = c.editorSession;
    final page = switch (c.activeTab) {
      'proxies' => const ProxiesView(isMobile: false),
      'profiles' => const ProfilesView(isMobile: false),
      'connections' => const ConnectionsView(isMobile: false),
      'logs' => const LogsView(isMobile: false),
      _ => ControlView(controller: c, isMobile: false),
    };
    if (modalEditor) return page;
    return CxSlideOverlay(
      overlayKey: editor,
      overlay: profile == null || editor == null
          ? null
          : GlassBlur(
              color: context.cx.glassContent,
              blur: 22,
              child: ProfileEditorView(
                controller: c,
                profile: profile,
                session: editor,
                isMobile: false,
              ),
            ),
      child: page,
    );
  }
}
