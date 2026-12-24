import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

/// Compile the authored curriculum without using the textbook/AI pipeline.
/// Run with --check to detect stale bundled content without writing files.
void main(List<String> arguments) {
  if (arguments.any((arg) => arg != '--check')) {
    stderr.writeln(
      'Usage: dart run tools/poem_importer/bin/import_english_phonics.dart [--check]',
    );
    exitCode = 64;
    return;
  }
  final source = File.fromUri(
    Platform.script.resolve('../data/sources/english_phonics.yaml'),
  );
  final destination = File.fromUri(
    Platform.script.resolve('../../../assets/data/english_phonics.json'),
  );
  final curriculum = _plain(loadYaml(source.readAsStringSync()));
  if (curriculum is! Map<String, Object?> || curriculum['schemaVersion'] != 1) {
    throw const FormatException('Invalid English phonics curriculum source');
  }
  final encoded = '${const JsonEncoder.withIndent('  ').convert(curriculum)}\n';
  if (arguments.contains('--check')) {
    if (!destination.existsSync() ||
        destination.readAsStringSync() != encoded) {
      stderr.writeln('English phonics asset is stale. Run the importer first.');
      exitCode = 1;
      return;
    }
  } else {
    destination.writeAsStringSync(encoded);
  }
  stdout.writeln(
    'English phonics: ${(curriculum['lessons'] as List).length} lessons; asset ${arguments.contains('--check') ? 'current' : 'generated'}.',
  );
}

Object? _plain(Object? value) {
  if (value is Map) {
    return <String, Object?>{
      for (final entry in value.entries) _key(entry.key): _plain(entry.value),
    };
  }
  if (value is List) return value.map(_plain).toList();
  if (value == null || value is String || value is num || value is bool) {
    return value;
  }
  throw FormatException('Unsupported YAML value: ${value.runtimeType}');
}

String _key(Object? key) {
  if (key is! String) {
    throw const FormatException('Curriculum keys must be strings');
  }
  return key;
}
