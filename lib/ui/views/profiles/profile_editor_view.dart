import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../widgets/common.dart';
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
  late final _text = TextEditingController(text: _session.text);
  late final _focus = FocusNode(
    onKeyEvent: widget.controller.isAndroid ? _handleEnter : null,
  );

  @override
  void initState() {
    super.initState();
    if (!_preview) _text.addListener(() => _session.textChanged(_text.text));
  }

  KeyEventResult _handleEnter(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent ||
        (event.logicalKey != LogicalKeyboardKey.enter &&
            event.logicalKey != LogicalKeyboardKey.numpadEnter) ||
        !_text.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    _insertNewline();
    return KeyEventResult.handled;
  }

  void _insertNewline() {
    if (_preview || _saving || !_focus.hasPrimaryFocus) return;
    final value = _text.value;
    final selection = value.selection;
    Actions.invoke(
      _focus.context!,
      ReplaceTextIntent(
        value.copyWith(
          selection: TextSelection.collapsed(offset: selection.end),
          composing: TextRange.empty,
        ),
        '\n',
        selection,
        SelectionChangedCause.keyboard,
      ),
    );
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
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

    final editorCard = GlassCard(
      padding: const EdgeInsets.all(12),
      child: Container(
        decoration: BoxDecoration(
          color: cx.codeBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: ScrollbarTheme(
          data: codeScrollbarTheme(),
          child: TextField(
            controller: _text,
            focusNode: _focus,
            onEditingComplete: c.isAndroid ? _insertNewline : null,
            readOnly: _preview || _saving,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            autocorrect: false,
            enableIMEPersonalizedLearning: false,
            maxLines: null,
            expands: true,
            textAlignVertical: TextAlignVertical.top,
            cursorColor: cx.accent2,
            style: context.text(
              size: 12,
              color: cx.codeFg,
              mono: true,
              height: 1.65,
            ),
            decoration: const InputDecoration(
              border: InputBorder.none,
              contentPadding: EdgeInsets.all(14),
              isCollapsed: false,
            ),
          ),
        ),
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
                  listenable: _text,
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
        Expanded(child: editorCard),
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
