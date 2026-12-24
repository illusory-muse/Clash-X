import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../widgets/common.dart';
import 'profile_dialog.dart';

Future<void> showAddProfileModal(
  BuildContext context,
  AppController controller,
) => showProfileDialog(
  context,
  controller,
  (_) => _AddProfileDialog(controller: controller),
);

class _AddProfileDialog extends StatefulWidget {
  const _AddProfileDialog({required this.controller});

  final AppController controller;

  @override
  State<_AddProfileDialog> createState() => _AddProfileDialogState();
}

class _AddProfileDialogState extends ProfileFormState<_AddProfileDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _url = TextEditingController();
  String _mode = 'url';

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _import() {
    final c = widget.controller;
    final name = _name.text.trim();
    if (_mode == 'url') {
      final url = _url.text.trim();
      if (url.isEmpty) throw const FormatException('请输入订阅URL');
      return c.addUrlProfile(name: name, url: url);
    }
    final picked = file;
    if (picked == null) throw const FormatException('请选择本地配置文件');
    return c.addLocalProfile(name: name, content: picked.content);
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final picked = file;
    return ProfileDialog(
      title: '添加配置',
      canSubmit:
          !widget.controller.webReadOnly &&
          !picking &&
          (_mode == 'url' ? _url.text.trim().isNotEmpty : picked != null),
      action: '导入',
      busy: saving,
      error: error,
      onSubmit: () => submit(_import),
      fields: [
        AppleSegmented<String>(
          items: const [
            SegItem(value: 'url', label: '订阅链接'),
            SegItem(value: 'file', label: '本地文件'),
          ],
          value: _mode,
          height: 30,
          onChanged: (v) => setState(() {
            _mode = v;
            error = null;
          }),
        ),
        ProfileField(label: '配置名称', hintText: '选填', controller: _name),
        if (_mode == 'url')
          ProfileField(
            label: '订阅 URL',
            hintText: '请输入订阅URL',
            controller: _url,
            onChanged: fieldChanged,
            url: true,
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '选择配置文件',
                style: context.text(
                  size: 12,
                  weight: FontWeight.w500,
                  color: cx.text2,
                ),
              ),
              const SizedBox(height: 4),
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => pickFile(widget.controller, suggestName: _name),
                  child: Container(
                    height: 94,
                    decoration: BoxDecoration(
                      color: cx.glassSubtle,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: cx.borderStrong),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(LucideIcons.fileUp, size: 20, color: cx.text2),
                        const SizedBox(height: 6),
                        Text(
                          picked?.name ?? '点击选择本地配置文件',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.text(
                            size: 12,
                            weight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          picked == null
                              ? '支持 YAML / YML / TXT'
                              : '${picked.size} · 已就绪',
                          style: context.text(size: 11, color: cx.text3),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}
