import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../services/platform_adapter.dart';
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../widgets/common.dart';

Future<void> showAddProfileModal(
  BuildContext context,
  AppController controller,
) {
  return showGlassDialog<void>(
    context: context,
    maxWidth: 440,
    builder: (dialogContext) => _AddProfileDialog(controller: controller),
  );
}

class _AddProfileDialog extends StatefulWidget {
  const _AddProfileDialog({required this.controller});

  final AppController controller;

  @override
  State<_AddProfileDialog> createState() => _AddProfileDialogState();
}

class _AddProfileDialogState extends State<_AddProfileDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _url = TextEditingController();
  String _mode = 'url';
  String? _fileName;
  String? _fileContent;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['yaml', 'yml', 'txt'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final content = await PlatformAdapter.readPickedFile(
        file.path,
        file.bytes,
      );
      if (!mounted) return;
      setState(() {
        _fileName = file.name;
        _fileContent = content;
        _error = null;
        if (_name.text.trim().isEmpty) {
          _name.text = file.name.replaceFirst(
            RegExp(r'\.(ya?ml|txt)$', caseSensitive: false),
            '',
          );
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '读取文件失败：$e');
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final c = widget.controller;
    final name = _name.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_mode == 'url') {
        final url = _url.text.trim();
        if (url.isEmpty) {
          throw Exception('请输入订阅 URL');
        }
        await c.addUrlProfile(name: name, url: url);
      } else {
        if (_fileContent == null) {
          throw Exception('请选择本地配置文件');
        }
        await c.addLocalProfile(name: name, content: _fileContent!);
      }
      if (!mounted) return;
      final importedName = c.activeProfileOrNull?.name ?? '';
      Navigator.of(context).pop();
      c.showToast('已导入 $importedName 并生效');
    } catch (e) {
      if (!mounted) return;
      var message = e.toString();
      for (final prefix in [
        'Exception: ',
        'FormatException: ',
        'SubscriptionFetchException: ',
        'ApiException: ',
      ]) {
        if (message.startsWith(prefix)) {
          message = message.substring(prefix.length);
        }
      }
      setState(() => _error = message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '添加配置',
                  style: context.text(size: 14, weight: FontWeight.w600),
                ),
              ),
              SoftIconButton(
                icon: LucideIcons.x,
                size: 26,
                iconSize: 14,
                bg: Colors.transparent,
                onTap: _busy ? null : () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: 14),
          AppleSegmented<String>(
            items: const [
              SegItem(value: 'url', label: '订阅链接'),
              SegItem(value: 'file', label: '本地文件'),
            ],
            value: _mode,
            height: 30,
            onChanged: (v) {
              if (_busy) return;
              setState(() {
                _mode = v;
                _error = null;
              });
            },
          ),
          const SizedBox(height: 14),
          Text(
            '配置名称',
            style: context.text(
              size: 12,
              weight: FontWeight.w500,
              color: cx.text2,
            ),
          ),
          const SizedBox(height: 6),
          _DialogInput(controller: _name, hint: '例如：HomeLab-JP'),
          const SizedBox(height: 12),
          if (_mode == 'url') ...[
            Text(
              '订阅 URL',
              style: context.text(
                size: 12,
                weight: FontWeight.w500,
                color: cx.text2,
              ),
            ),
            const SizedBox(height: 6),
            _DialogInput(
              controller: _url,
              hint: 'https://sub.example.com/mihomo.yaml',
              mono: true,
              keyboardType: TextInputType.url,
            ),
          ] else ...[
            Text(
              '选择配置文件',
              style: context.text(
                size: 12,
                weight: FontWeight.w500,
                color: cx.text2,
              ),
            ),
            const SizedBox(height: 6),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _busy ? null : _pickFile,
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
                        _fileName ?? '点击选择本地配置文件',
                        style: context.text(size: 12, weight: FontWeight.w500),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _fileName == null
                            ? '支持 YAML / YML / TXT'
                            : '${((_fileContent?.length ?? 0) / 1024).ceil()} KB · 已就绪',
                        style: context.text(size: 11, color: cx.text3),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: cx.bad.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _error!,
                style: context.text(size: 11, color: cx.bad, height: 1.4),
              ),
            ),
          ],
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SoftButton(
                label: '取消',
                bg: cx.glassSubtle,
                border: false,
                height: 32,
                onTap: _busy ? null : () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: 8),
              PrimaryButton(
                label: _busy ? '导入中...' : '导入并热重载',
                height: 32,
                enabled: !_busy,
                onTap: _save,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DialogInput extends StatelessWidget {
  const _DialogInput({
    required this.controller,
    required this.hint,
    this.mono = false,
    this.keyboardType,
  });

  final TextEditingController controller;
  final String hint;
  final bool mono;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      cursorColor: cx.accent,
      style: context.text(
        size: 13,
        mono: mono,
        color: cx.text1,
        weight: FontWeight.w500,
      ),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: cx.glassSubtle,
        hintText: hint,
        hintStyle: context.text(size: 12, color: cx.text3),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.borderSoft),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.accent, width: 1.2),
        ),
      ),
    );
  }
}
