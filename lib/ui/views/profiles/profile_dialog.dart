import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../widgets/common.dart';

Future<void> showProfileDialog(
  BuildContext context,
  AppController controller,
  WidgetBuilder builder,
) => showGlassDialog<void>(
  context: context,
  controller: controller,
  maxWidth: ProfileDialog.maxWidth,
  avoidKeyboard: true,
  barrierDismissible: false,
  // Flutter also disables Escape with the barrier. Keep explicit cancellation
  // available before a field is focused and respect the form's busy PopScope.
  builder: (dialog) => CallbackShortcuts(
    bindings: {
      const SingleActivator(
        LogicalKeyboardKey.escape,
        includeRepeats: false,
      ): () =>
          Navigator.maybePop(dialog),
    },
    child: FocusScope(autofocus: true, child: builder(dialog)),
  ),
);

abstract class ProfileFormState<T extends StatefulWidget> extends State<T> {
  ({String name, String content, String size})? file;
  String? error;
  bool saving = false;
  bool picking = false;

  void fieldChanged(String _) => setState(() => error = null);

  Future<void> pickFile(
    AppController controller, {
    TextEditingController? suggestName,
    String? originalYaml,
  }) async {
    if (saving || picking) return;
    setState(() => picking = true);
    try {
      final picked = await controller.pickProfileFile();
      if (!mounted || picked == null) return;
      if (picked.content.trim().isEmpty) {
        throw const FormatException('配置文件内容为空');
      }
      file = picked.content == originalYaml
          ? null
          : (
              name: picked.name,
              content: picked.content,
              size: formatProfileSize(picked.content),
            );
      if (suggestName != null && suggestName.text.trim().isEmpty) {
        suggestName.text = picked.name.replaceFirst(
          RegExp(r'\.(ya?ml|txt)$', caseSensitive: false),
          '',
        );
      }
      error = null;
    } catch (e) {
      file = null;
      error = '读取文件失败：${errorText(e)}';
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> submit(
    Future<void> Function() save, {
    VoidCallback? afterClose,
  }) async {
    if (saving || picking) return;
    FocusScope.of(context).unfocus();
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await save();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        saving = false;
        error = errorText(e);
      });
      return;
    }
    if (!mounted || !ModalRoute.of(context)!.isCurrent) return;
    Navigator.of(context).pop();
    afterClose?.call();
  }
}

class ProfileDialog extends StatelessWidget {
  const ProfileDialog({
    super.key,
    required this.title,
    required this.fields,
    this.canSubmit = true,
    required this.action,
    required this.onSubmit,
    required this.busy,
    required this.error,
  });

  static const maxWidth = 448.0;

  final String title;
  final bool canSubmit;
  final List<Widget> fields;
  final String action;
  final VoidCallback onSubmit;
  final bool busy;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    void cancel() => Navigator.of(context).maybePop();
    return PopScope<Object?>(
      canPop: !busy,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: context.text(size: 14, weight: FontWeight.w600),
                  ),
                ),
                SoftIconButton(
                  icon: LucideIcons.x,
                  size: 24,
                  iconSize: 16,
                  fg: cx.text3,
                  bg: Colors.transparent,
                  tooltip: '关闭',
                  onTap: busy ? null : cancel,
                ),
              ],
            ),
            const SizedBox(height: 16),
            AbsorbPointer(
              absorbing: busy,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: fields,
              ),
            ),
            if (error != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: cx.bad.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  error!,
                  style: context.text(size: 11, color: cx.bad, height: 1.4),
                ),
              ),
            ],
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                SoftButton(
                  label: '取消',
                  bg: cx.glassSubtle,
                  border: false,
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  onTap: busy ? null : cancel,
                ),
                PrimaryButton(
                  label: busy ? '$action中...' : action,
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  enabled: !busy && canSubmit,
                  disabledColors: cx.disabledButtonColors,
                  onTap: onSubmit,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class ProfileField extends StatelessWidget {
  const ProfileField({
    super.key,
    required this.label,
    required this.hintText,
    required this.controller,
    this.onChanged,
    this.url = false,
    this.lines = 1,
  });

  final String label;
  final String hintText;
  final TextEditingController controller;
  final ValueChanged<String>? onChanged;
  final bool url;
  final int lines;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: cx.borderSoft),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: context.text(
            size: 12,
            weight: FontWeight.w500,
            color: cx.text2,
          ),
        ),
        const SizedBox(height: 4),
        Semantics(
          label: label,
          child: TextField(
            controller: controller,
            onChanged: onChanged,
            minLines: lines,
            maxLines: lines,
            keyboardType: url ? TextInputType.url : TextInputType.text,
            textInputAction: TextInputAction.done,
            autocorrect: !url,
            enableIMEPersonalizedLearning: !url,
            cursorColor: cx.accent,
            style: context.text(size: url ? 12 : 14, mono: url, height: 1.45),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: cx.glassSubtle,
              hintText: hintText,
              hintStyle: context.text(size: 12, color: cx.text3),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 9,
              ),
              enabledBorder: border,
              focusedBorder: border.copyWith(
                borderSide: BorderSide(color: cx.accent, width: 1.2),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
