import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../models/models.dart';
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import 'profile_editor_view.dart';

/// Web configuration preview/YAML editor is a centered modal instead of the
/// desktop right-to-left page slide.
class WebProfileEditorModal extends StatefulWidget {
  const WebProfileEditorModal({
    super.key,
    required this.controller,
    required this.profile,
    required this.session,
  });

  final AppController controller;
  final Profile profile;
  final ProfileEditSession session;

  @override
  State<WebProfileEditorModal> createState() => _WebProfileEditorModalState();
}

class _WebProfileEditorModalState extends State<WebProfileEditorModal>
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
