import 'dart:convert';

// Emit only unambiguous identifiers as plain text. JSON string literals are
// valid YAML scalars and leave CIDR slashes unescaped for Mihomo's Go parser.
final _identifier = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_.-]*$');
final _nonPrintable = RegExp(r'[\x7f-\x9f\u2028\u2029\ufffe\uffff]');
const _reserved = {'true', 'false', 'null', 'yes', 'no', 'on', 'off', 'y', 'n'};

String _scalar(Object? value) {
  if (value is String &&
      _identifier.hasMatch(value) &&
      !_reserved.contains(value.toLowerCase())) {
    return value;
  }
  if (value is num && !value.isFinite) {
    throw const FormatException('配置中不能包含非有限数值');
  }
  return jsonEncode(value).replaceAllMapped(
    _nonPrintable,
    (match) =>
        r'\u' + match[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0'),
  );
}

/// Writes the normalized map as block YAML, without anchors or custom tags.
String encodeRuntimeYaml(Map<String, dynamic> config) {
  final output = StringBuffer();

  void write(Object? value, String indent, {bool afterDash = false}) {
    if (value is Map && value.isNotEmpty) {
      var first = true;
      for (final entry in value.entries) {
        if (!first || !afterDash) output.write(indent);
        output.write('${_scalar(entry.key)}:');
        final field = entry.value;
        if (field is Map && field.isNotEmpty ||
            field is List && field.isNotEmpty) {
          output.writeln();
          write(field, '$indent  ');
        } else {
          output.writeln(' ${_scalar(field)}');
        }
        first = false;
      }
    } else if (value is List && value.isNotEmpty) {
      for (final item in value) {
        output.write('$indent-');
        if (item is List && item.isNotEmpty) {
          output.writeln();
        } else {
          output.write(' ');
        }
        write(item, '$indent  ', afterDash: true);
      }
    } else {
      output.writeln(_scalar(value));
    }
  }

  write(config, '');
  return output.toString();
}
