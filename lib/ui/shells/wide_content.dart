import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';
import '../app_scope.dart';
import '../views/profiles/profile_editor_view.dart';
import '../widgets/common.dart';
import 'shell_page.dart';

class WideContent extends StatelessWidget {
  const WideContent({super.key, this.modalEditor = false});

  final bool modalEditor;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final profile = c.editingProfile;
    final editor = c.editorSession;
    final page = ShellPage.fromTab(c.activeTab).content(c, isMobile: false);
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
