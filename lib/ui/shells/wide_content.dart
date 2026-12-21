import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/models.dart';
import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../views/connections_view.dart';
import '../app_scope.dart';
import '../views/control_view.dart';
import '../views/logs_view.dart';
import '../views/profiles/profile_editor_view.dart';
import '../views/profiles_view.dart';
import '../views/proxies_view.dart';
import '../widgets/common.dart';

class WideContent extends StatelessWidget {
  const WideContent({super.key});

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
    if (profile == null || editor == null) return page;
    if (!c.isWeb) {
      return CxSlideOverlay(
        overlayKey: editor,
        overlay: GlassBlur(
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
    return Stack(
      fit: StackFit.expand,
      children: [
        page,
        Positioned.fill(
          child: _WebEditorModal(
            key: ValueKey(editor),
            controller: c,
            profile: profile,
            session: editor,
          ),
        ),
      ],
    );
  }
}

/// Web configuration preview/YAML editor is a centered modal instead of the
/// desktop right-to-left page slide.
class _WebEditorModal extends StatefulWidget {
  const _WebEditorModal({
    super.key,
    required this.controller,
    required this.profile,
    required this.session,
  });

  final AppController controller;
  final Profile profile;
  final ProfileEditSession session;

  @override
  State<_WebEditorModal> createState() => _WebEditorModalState();
}

class _WebEditorModalState extends State<_WebEditorModal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  )..forward();
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
  );

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = widget.controller;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): c.closeEditor,
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = (constraints.maxWidth - 48).clamp(280.0, 760.0);
            final height = (constraints.maxHeight - 64).clamp(260.0, 620.0);
            return Stack(
              fit: StackFit.expand,
              children: [
                FadeTransition(
                  opacity: _curve,
                  child: GestureDetector(
                    key: const ValueKey('web-editor-barrier'),
                    behavior: HitTestBehavior.opaque,
                    onTap: c.closeEditor,
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                      child: ColoredBox(
                        color: cx.isDark
                            ? const Color.fromRGBO(0, 0, 0, 0.52)
                            : const Color.fromRGBO(15, 23, 42, 0.40),
                      ),
                    ),
                  ),
                ),
                Center(
                  child: FadeTransition(
                    opacity: _curve,
                    child: ScaleTransition(
                      scale: Tween<double>(begin: 0.96, end: 1).animate(_curve),
                      child: Container(
                        key: const ValueKey('web-editor-dialog'),
                        width: width,
                        height: height,
                        decoration: BoxDecoration(
                          color: cx.isDark
                              ? const Color(0xFF1D212B)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: cx.borderSoft),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: cx.isDark ? 0.6 : 0.24,
                              ),
                              blurRadius: 44,
                              spreadRadius: -8,
                              offset: const Offset(0, 18),
                            ),
                          ],
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: ProfileEditorView(
                          controller: c,
                          profile: widget.profile,
                          session: widget.session,
                          isMobile: false,
                          dialog: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
