import 'package:flutter/material.dart';

import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../app_scope.dart';
import '../../widgets/dialogs.dart';
import 'profile_dialog.dart';

bool isEditorHostCurrent(BuildContext context, AppController controller) {
  if (ModalRoute.isCurrentOf(context) != true) return false;
  final scope = context.getInheritedWidgetOfExactType<AppScope>();
  return scope == null || scope.notifier == controller;
}

/// Keep the requested navigation tied to the draft that was on screen. A
/// dialog covers the host route immediately, including between successive
/// back/keyboard events before the next frame.
Future<void> dismissProfileEditor(
  BuildContext context,
  AppController controller,
  ProfileEditSession? session, {
  VoidCallback? afterClose,
  bool Function()? canProceed,
}) async {
  bool current() =>
      context.mounted &&
      isEditorHostCurrent(context, controller) &&
      controller.editorSession == session &&
      session?.saving != true &&
      (canProceed?.call() ?? true);

  if (!current()) return;
  if (session != null) {
    final modified = session.modified;
    if (modified) {
      final draft = session.text;
      final discard = await showGlassDialog<bool>(
        context: context,
        controller: controller,
        avoidKeyboard: true,
        builder: (dialog) => ProfileDialog(
          title: '放弃未保存的修改？',
          fields: [
            Text(
              '离开编辑器后，本次对配置文件的修改将丢失。',
              style: dialog.text(size: 12, color: dialog.cx.text2),
            ),
          ],
          busy: false,
          error: null,
          action: '放弃修改',
          onSubmit: () {
            if (dialog.mounted && ModalRoute.isCurrentOf(dialog) == true) {
              Navigator.of(dialog).pop(true);
            }
          },
        ),
      );
      if (discard != true || !current() || session.text != draft) return;
    }
    controller.closeEditor(discard: modified);
  }
  if (controller.editorSession == null && (canProceed?.call() ?? true)) {
    afterClose?.call();
  }
}

void selectTab(BuildContext context, AppController controller, String tab) {
  if (tab == controller.activeTab) return;
  dismissProfileEditor(
    context,
    controller,
    controller.editorSession,
    afterClose: () => controller.setTab(tab),
  );
}
