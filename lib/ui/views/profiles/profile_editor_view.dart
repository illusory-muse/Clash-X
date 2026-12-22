import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../widgets/common.dart';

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
  late final _text = TextEditingController(text: _session.initialText);
  late final _focus = FocusNode(
    onKeyEvent: widget.controller.isAndroid ? _handleEnter : null,
  );
  bool _saving = false;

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

  Future<void> _save() async {
    if (_saving || _session != widget.controller.editorSession) return;
    setState(() => _saving = true);
    final c = widget.controller;
    try {
      await c.saveProfile(
        profileId: widget.profile.id,
        expectedRawYaml: _session.original,
        rawYaml: _text.text,
      );
      if (!mounted || _session != c.editorSession) return;
      c.closeEditor();
    } catch (e) {
      if (!mounted) return;
      c.showToast(errorText(e));
    } finally {
      if (mounted) setState(() => _saving = false);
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
        child: TextField(
          controller: _text,
          focusNode: _focus,
          onEditingComplete: c.isAndroid ? _insertNewline : null,
          readOnly: _preview || _saving,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          autocorrect: false,
          enableIMEPersonalizedLearning: false,
          onChanged: _preview ? null : _session.textChanged,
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
    );

    final mobile = widget.isMobile;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: mobile ? 10 : 14,
      children: [
        Row(
          spacing: mobile ? 8 : 10,
          children: [
            if (mobile)
              SoftIconButton(
                icon: LucideIcons.chevronLeft,
                size: 32,
                iconSize: 16,
                radius: 999,
                bg: cx.glassSubtle,
                tooltip: '返回',
                onTap: c.closeEditor,
              )
            else
              SoftButton(
                label: '返回',
                icon: LucideIcons.arrowLeft,
                onTap: c.closeEditor,
                height: 32,
                bg: cx.glassCard,
              ),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text(
                  size: mobile ? 16 : 14,
                  weight: mobile ? FontWeight.w700 : FontWeight.w600,
                  letterSpacing: mobile ? -0.2 : null,
                ),
              ),
            ),
            if (!_preview)
              PrimaryButton(
                label: _saving ? '保存中...' : '保存',
                icon: _saving || mobile ? null : LucideIcons.check,
                height: 32,
                onTap: _saving ? null : _save,
                enabled: !_saving,
              ),
          ],
        ),
        Expanded(child: editorCard),
      ],
    );
    if (!mobile) {
      return Padding(
        padding: EdgeInsets.all(widget.dialog ? 16 : 20),
        child: content,
      );
    }
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      padding: EdgeInsets.fromLTRB(
        16,
        4,
        16,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: content,
    );
  }
}
