import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

/// Offline authored source → bundled asset. No model or media API calls.
void main(List<String> arguments) {
  if (arguments.any((arg) => arg != '--check')) {
    stderr.writeln('Usage: import_english_initiation.dart [--check]');
    exitCode = 64;
    return;
  }
  final source = File.fromUri(
    Platform.script.resolve('../data/sources/english_initiation.yaml'),
  );
  final destination = File.fromUri(
    Platform.script.resolve('../../../assets/data/english_initiation.json'),
  );
  final data = _plain(loadYaml(source.readAsStringSync()));
  if (data is! Map<String, Object?> ||
      data['schemaVersion'] != 1 ||
      (data['lessons'] as List).length != 96) {
    throw const FormatException('Incomplete English initiation source');
  }
  final encoded = '${const JsonEncoder.withIndent('  ').convert(data)}\n';
  if (arguments.contains('--check')) {
    if (!destination.existsSync() ||
        destination.readAsStringSync() != encoded) {
      stderr.writeln('English initiation asset is stale; run the importer.');
      exitCode = 1;
      return;
    }
  } else {
    destination.writeAsStringSync(encoded);
  }
  stdout.writeln('English initiation: 96 lessons; asset current.');
}

Object? _plain(Object? value) {
  if (value is Map) {
    return <String, Object?>{
      for (final e in value.entries) (e.key as String): _plain(e.value),
    };
  }
  if (value is List) return value.map(_plain).toList();
  if (value == null || value is String || value is num || value is bool)
    return value;
  throw const FormatException('Unsupported curriculum YAML value');
}
