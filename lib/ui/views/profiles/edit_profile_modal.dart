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

  String? get _changedName {
    final name = _name.text.trim();
    return name.isEmpty || name == widget.profile.name ? null : name;
  }

  String? get _changedUrl {
    final url = _url?.text.trim();
    return url == widget.profile.url ? null : url;
  }

  @override
  void dispose() {
    _name.dispose();
    _url?.dispose();
    super.dispose();
  }

  Future<void> _save({bool openYaml = false}) {
    final c = widget.controller;
    final profile = widget.profile;
    final draft = file?.content;
    if ((openYaml || draft != null) && c.editorHasChanges) {
      setState(() => error = '编辑器有未保存的修改，请先保存或返回后再替换');
      return Future.value();
    }
    // Opening the editor commits the metadata, not the uploaded draft.
    return submit(
      () => c.saveProfile(
        profileId: profile.id,
        expectedMetadata: profile,
        name: _changedName,
        url: _changedUrl,
        rawYaml: openYaml ? null : draft,
        expectedRawYaml: draft == null ? null : profile.rawYaml,
      ),
      afterClose: () {
        if (openYaml) {
          c.openEditor(profile.id, rawDraft: draft);
        } else if (draft != null && c.editingProfileId == profile.id) {
          c.closeEditor();
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final hasSource = _url?.text.trim().isNotEmpty ?? true;
    final modified =
        _changedName != null || _changedUrl != null || file != null;
    final updated = file == null ? formatRelativeTime(profile.updatedAt) : '刚刚';
    return ProfileDialog(
      title: '编辑配置',
      canSubmit:
          !widget.controller.webReadOnly && !picking && hasSource && modified,
      action: '保存',
      busy: saving,
      error: error,
      onSubmit: _save,
      fields: [
        ProfileField(label: '名称', controller: _name, onChanged: fieldChanged),
        if (_url case final url?)
          ProfileField(
            label: '订阅地址',
            controller: url,
            url: true,
            lines: 2,
            onChanged: fieldChanged,
          ),
        _ProfileFileActions(
          metadata: '${file?.size ?? _originalSize} · $updated',
          onEdit: picking || widget.controller.webReadOnly
              ? null
              : () => _save(openYaml: true),
          onUpload: picking
              ? null
              : () =>
                    pickFile(widget.controller, originalYaml: profile.rawYaml),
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
