import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../widgets/common.dart';
import 'profile_dialog.dart';

Future<void> showEditProfileModal(
  BuildContext context,
  AppController controller,
  Profile profile,
) => showProfileDialog(
  context,
  controller,
  (_) => _EditProfileDialog(controller: controller, profile: profile),
);

class _EditProfileDialog extends StatefulWidget {
  const _EditProfileDialog({required this.controller, required this.profile});

  final AppController controller;
  final Profile profile;

  @override
  State<_EditProfileDialog> createState() => _EditProfileDialogState();
}

class _EditProfileDialogState extends ProfileFormState<_EditProfileDialog> {
  late final _name = TextEditingController(text: widget.profile.name);
  late final _url = widget.profile.isSubscription
      ? TextEditingController(text: widget.profile.url)
      : null;
  late final _originalSize = formatProfileSize(widget.profile.rawYaml);

  @override
  void dispose() {
    _name.dispose();
    _url?.dispose();
    super.dispose();
  }

  void _openEditor() {
    final c = widget.controller;
    if (c.hasProtectedDraft) {
      setState(() => error = '编辑器有未保存的修改，请先保存或返回后再替换');
      return;
    }
    Navigator.of(context).pop();
    c.openEditor(widget.profile.id);
  }

  Future<void> _save() {
    final c = widget.controller;
    final profile = widget.profile;
    final enteredName = _name.text.trim();
    final enteredUrl = _url?.text.trim();
    final name = enteredName == profile.name ? null : enteredName;
    final url = enteredUrl == profile.url ? null : enteredUrl;
    final draft = file?.content;
    final refresh = profile.isSubscription && draft == null;
    final replacesEditor =
        (refresh || draft != null) && c.editingProfileId == profile.id;
    if (replacesEditor && c.hasProtectedDraft) {
      setState(() => error = '编辑器有未保存的修改，请先保存或返回后再替换');
      return Future.value();
    }
    final editor = c.editorSession;
    return submit(
      () => refresh
          ? c.saveSubscription(profile, name: name, url: url)
          : c.saveProfile(
              profileId: profile.id,
              expectedMetadata: profile,
              name: name,
              url: url,
              rawYaml: draft,
              expectedRawYaml: draft == null ? null : profile.rawYaml,
            ),
      afterClose: () {
        if (replacesEditor && identical(c.editorSession, editor)) {
          c.closeEditor();
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final canEdit = !widget.controller.webReadOnly && !picking;
    final canSubmit =
        canEdit &&
        _name.text.trim().isNotEmpty &&
        (_url?.text.trim().isNotEmpty ?? true);
    final updated = file == null ? formatRelativeTime(profile.updatedAt) : '刚刚';
    return ProfileDialog(
      title: '编辑配置',
      canSubmit: canSubmit,
      action: '保存',
      busy: saving,
      error: error,
      onSubmit: _save,
      fields: [
        ProfileField(
          label: '名称',
          hintText: '请输入配置名称',
          controller: _name,
          onChanged: fieldChanged,
        ),
        if (_url case final url?)
          ProfileField(
            label: '订阅地址',
            hintText: '请输入订阅URL',
            controller: url,
            url: true,
            lines: 2,
            onChanged: fieldChanged,
          ),
        _ProfileFileActions(
          metadata: '${file?.size ?? _originalSize} · $updated',
          onEdit: canEdit ? _openEditor : null,
          onUpload: picking ? null : () => pickFile(widget.controller),
        ),
      ],
    );
  }
}

class _ProfileFileActions extends StatelessWidget {
  const _ProfileFileActions({
    required this.metadata,
    required this.onEdit,
    required this.onUpload,
  });

  final String metadata;
  final VoidCallback? onEdit;
  final VoidCallback? onUpload;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '配置文件',
          style: context.text(
            size: 12,
            weight: FontWeight.w500,
            color: cx.text2,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          metadata,
          style: context.text(size: 11, color: cx.text3, mono: true),
        ),
      ],
    );
    final buttons = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        SoftButton(
          label: '编辑',
          icon: LucideIcons.pencil,
          height: 30,
          bg: cx.glassSubtle,
          fg: onEdit == null ? cx.disabledButtonColors.foreground : null,
          onTap: onEdit,
        ),
        SoftButton(
          label: '上传',
          icon: LucideIcons.upload,
          height: 30,
          bg: cx.glassSubtle,
          onTap: onUpload,
        ),
      ],
    );
    return Container(
      padding: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: cx.borderSoft)),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 10,
        children: [details, buttons],
      ),
    );
  }
}
