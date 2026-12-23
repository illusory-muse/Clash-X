import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

List<File> _dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'))
    .toList();

void _expectNoImport(String dir, List<String> forbidden) {
  final violations = <String>[];
  for (final file in _dartFiles(dir)) {
    for (final line in file.readAsLinesSync()) {
      final trimmed = line.trim();
      if (!trimmed.startsWith('import ') && !trimmed.startsWith('export ')) {
        continue;
      }
      for (final pattern in forbidden) {
        if (trimmed.contains(pattern)) {
          violations.add('${file.path}: $trimmed');
        }
      }
    }
  }
  expect(violations, isEmpty, reason: violations.join('\n'));
}

void main() {
  test('shared widgets and views stay independent of their hosts', () {
    _expectNoImport('lib/ui/widgets', ['/views/', '/shells/']);
    _expectNoImport('lib/ui/views', ['/shells/']);
  });

  test(
    'UI layer only depends on state/models/theme/widgets, not infrastructure',
    () {
      _expectNoImport('lib/ui', ['/services/', 'package:file_picker']);
    },
  );

  test(
    'application state never reaches into UI or platform plugins directly',
    () {
      _expectNoImport('lib/state', [
        '/ui/',
        'package:file_picker',
        'package:shared_preferences',
      ]);
    },
  );

  test('control protocol and reconciliation stay independent of adapters', () {
    _expectNoImport('lib/client', [
      '/services/',
      '/state/',
      '/ui/',
      'dart:io',
      'package:flutter',
      'package:dio',
    ]);
  });

  test('services do not depend on application state or UI', () {
    _expectNoImport('lib/services', ['/state/', '/ui/']);
  });

  test(
    'domain logic is independent from services, state, UI and Flutter plugins',
    () {
      _expectNoImport('lib/domain', [
        '/services/',
        '/state/',
        '/ui/',
        'package:flutter',
        'package:shared_preferences',
        'package:file_picker',
      ]);
    },
  );
}
