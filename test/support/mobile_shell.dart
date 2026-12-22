import 'package:clashx/state/app_controller.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/shells/mobile_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const androidVariant = TargetPlatformVariant({TargetPlatform.android});

Future<void> pumpMobileShell(WidgetTester tester, AppController controller) {
  addTearDown(controller.dispose);
  return tester.pumpWidget(
    MaterialApp(
      theme: buildCxTheme(dark: false),
      home: AppScope(
        controller: controller,
        child: const Material(
          type: MaterialType.transparency,
          child: MobileShell(),
        ),
      ),
    ),
  );
}
