import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../state/app_controller.dart';
import '../app_scope.dart';
import '../widgets/dialogs.dart';
import 'command_palette.dart';
import 'desktop_shell.dart';
import 'mobile_shell.dart';
import 'web_shell.dart';

class AdaptiveShell extends StatefulWidget {
  const AdaptiveShell({super.key});

  @override
  State<AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends State<AdaptiveShell> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'cx-shortcuts');
  bool _paletteOpen = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _openCommandPalette(
    BuildContext context,
    AppController c,
  ) async {
    if (!c.supportsProfiles ||
        c.editorSession?.saving == true ||
        _paletteOpen ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _paletteOpen = true;
    try {
      await showGlassDialog<void>(
        context: context,
        controller: c,
        maxWidth: 460,
        builder: (_) =>
            CommandPaletteDialog(controller: c, hostContext: context),
      );
    } finally {
      _paletteOpen = false;
    }
    if (context.mounted &&
        c.editorSession == null &&
        ModalRoute.of(context)?.isCurrent == true) {
      _focusNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final Widget shell;
    if (c.isWeb) {
      switch (c.supportsProfiles ? c.previewShell : null) {
        case 'mobile':
          shell = const MobileShell();
        case 'macos':
          shell = const DesktopShell(style: DesktopStyle.macos);
        case 'windows':
          shell = const DesktopShell(style: DesktopStyle.windows);
        case 'linux':
          shell = const DesktopShell(style: DesktopStyle.linux);
        default:
          shell = WebShell(
            onOpenCommandPalette: () => _openCommandPalette(context, c),
          );
      }
    } else if (c.isAndroid) {
      shell = const MobileShell();
    } else {
      shell = DesktopShell(style: DesktopShell.styleForPlatform());
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            _openCommandPalette(context, c),
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
            _openCommandPalette(context, c),
      },
      child: Focus(focusNode: _focusNode, autofocus: true, child: shell),
    );
  }
}
