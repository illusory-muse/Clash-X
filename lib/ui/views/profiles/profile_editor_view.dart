import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:re_editor/re_editor.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../widgets/common.dart';
import '../../widgets/yaml_editor.dart';
import 'profile_editor_dismissal.dart';

class ProfileEditorView extends StatefulWidget {
  const ProfileEditorView({
    super.key,
    required this.controller,
    required this.profile,
    required this.session,
    required this.isMobile,
    this.dialog = false,
  });

  final AppController controller;
  final Profile profile;
  final ProfileEditSession session;
  final bool isMobile;
  final bool dialog;

  @override
  State<ProfileEditorView> createState() => _ProfileEditorViewState();
}

class _ProfileEditorViewState extends State<ProfileEditorView> {
  late final _session = widget.session;
  bool get _preview => _session.readOnly;
  bool get _saving => _session.saving;
  late final _text = CodeLineEditingController.fromText(_session.text);
  late final _focus = FocusNode();
  late String _lastText = _session.text;
  final _changed = ValueNotifier<int>(0);
  bool _notifyScheduled = false;

  @override
  void initState() {
    super.initState();
    if (!_preview) _text.addListener(_onTextChanged);
  }

  // ReEditor notifies the supplied controller synchronously from its build
  // while binding it. Coalesce listener updates out of the build phase and
  // ignore selection-only notifications.
  void _onTextChanged() {
    final text = _text.text;
    if (text == _lastText) return;
    _lastText = text;
    _session.textChanged(text);
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      if (mounted) _changed.value++;
    });
  }

  @override
  void dispose() {
    _text.removeListener(_onTextChanged);
    _focus.dispose();
    _text.dispose();
    _changed.dispose();
    super.dispose();
  }

  void _dismiss() {
    if (mounted) dismissProfileEditor(context, widget.controller, _session);
  }

  void _save() {
    if (mounted && isEditorHostCurrent(context, widget.controller)) {
      widget.controller.saveEditor(_session);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = widget.controller;
    final title = '${_preview ? '预览' : '编辑'} · ${widget.profile.name}';

    final editor = Container(
      key: const ValueKey('profile-editor-surface'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: cx.codeBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: cx.isDark
              ? Colors.white.withValues(alpha: 0.08)
              : const Color(0x1F0F172A),
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x400F172A),
            blurRadius: 24,
            spreadRadius: -14,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: YamlEditor(
        controller: _text,
        focusNode: _focus,
        readOnly: _preview || _saving,
      ),
    );

    final mobile = widget.isMobile;
    final tablet = c.isAndroid && !mobile;
    final touchPadding = tablet ? SecondaryPageHeader.tabletPadding : 0.0;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: mobile ? 10 : 14 - touchPadding,
      children: [
        SecondaryPageHeader(
          title: title,
          compact: mobile,
          touchPadding: touchPadding,
          onBack: _saving ? null : _dismiss,
          action: _preview
              ? null
              : ListenableBuilder(
                  listenable: _changed,
                  builder: (context, _) => PrimaryButton(
                    label: _saving ? '保存中...' : '保存',
                    icon: _saving || mobile ? null : LucideIcons.check,
                    height: SecondaryPageHeader.buttonHeight,
                    touchPadding: touchPadding,
                    onTap: _save,
                    enabled: !c.webReadOnly && _session.canSave,
                    disabledColors: cx.disabledButtonColors,
                  ),
                ),
        ),
        Expanded(child: editor),
      ],
    );
    // Android keeps one editor and one system Back handler across resizes.
    if (!c.isAndroid && !mobile) {
      // Own focus without focusing the text field, so Escape still reaches
      // the editor after cancelling a dialog or leaving the field.
      return PopScope<Object?>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _dismiss();
        },
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(
              LogicalKeyboardKey.escape,
              includeRepeats: false,
            ): _dismiss,
          },
          child: FocusScope(
            child: Focus(
              autofocus: ModalRoute.isCurrentOf(context) == true,
              child: Padding(
                padding: EdgeInsets.all(widget.dialog ? 16 : 20),
                child: content,
              ),
            ),
          ),
        ),
      );
    }
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      padding: mobile
          ? EdgeInsets.fromLTRB(16, 4, 16, 16 + keyboard)
          : EdgeInsets.fromLTRB(
              20,
              20 - touchPadding,
              20,
              20 + keyboard + MediaQuery.paddingOf(context).bottom,
            ),
      child: content,
    );
  }
}
