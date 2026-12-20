import 'package:flutter/material.dart';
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
  });

  final AppController controller;
  final Profile profile;
  final ProfileEditSession session;
  final bool isMobile;
  bool get isOverride => session.override;

  @override
  State<ProfileEditorView> createState() => _ProfileEditorViewState();
}

class _ProfileEditorViewState extends State<ProfileEditorView> {
  late final _session = widget.session;
  late final _savedText = widget.isOverride
      ? widget.profile.overrideYaml
      : widget.profile.rawYaml;
  late final _text = TextEditingController(
    text: _session.rawDraft ?? _savedText,
  );
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _session.modified = _text.text != _savedText;
  }

  @override
  void dispose() {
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
        expectedRawYaml: widget.isOverride ? null : _savedText,
        rawYaml: widget.isOverride ? null : _text.text,
        overrideYaml: widget.isOverride ? _text.text : null,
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
    final title = '${widget.isOverride ? '覆写' : '编辑'} · ${widget.profile.name}';

    final editorCard = GlassCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: cx.codeBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              child: TextField(
                controller: _text,
                onChanged: (text) => _session.modified = text != _savedText,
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
        ],
      ),
    );

    if (widget.isMobile) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SoftIconButton(
                  icon: LucideIcons.chevronLeft,
                  size: 32,
                  iconSize: 16,
                  radius: 999,
                  bg: cx.glassSubtle,
                  onTap: c.closeEditor,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text(
                      size: 16,
                      weight: FontWeight.w700,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PrimaryButton(
                  label: _saving ? '保存中...' : '保存',
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  onTap: _saving ? null : _save,
                  enabled: !_saving,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(child: editorCard),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SoftButton(
                label: '返回',
                icon: LucideIcons.arrowLeft,
                onTap: c.closeEditor,
                height: 32,
                bg: cx.glassCard,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(size: 14, weight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 10),
              PrimaryButton(
                label: _saving ? '保存中...' : '保存',
                icon: _saving ? null : LucideIcons.check,
                height: 32,
                onTap: _saving ? null : _save,
                enabled: !_saving,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(child: editorCard),
        ],
      ),
    );
  }
}
