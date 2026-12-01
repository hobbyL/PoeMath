import 'dart:io';

import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    await FlutterRustBridgeNativeAssetsBuilder(
      cratePath: 'rust/offline_asr',
      extraCargoEnvironmentVariables: {
        if (_androidNdkPath() case final androidNdkPath?)
          'ANDROID_NDK': androidNdkPath,
      },
    ).run(input: input, output: output);
  });
}

String? _androidNdkPath() {
  final environment = Platform.environment;
  for (final variable in [
    'ANDROID_NDK',
    'ANDROID_NDK_HOME',
    'ANDROID_NDK_ROOT',
  ]) {
    final path = environment[variable];
    if (path != null && _isAndroidNdk(path)) return path;
  }

  final sdkRoot =
      environment['ANDROID_HOME'] ?? environment['ANDROID_SDK_ROOT'];
  if (sdkRoot == null) return null;

  final sideBySideNdk = Directory('$sdkRoot/ndk');
  if (sideBySideNdk.existsSync()) {
    final installed =
        sideBySideNdk
            .listSync()
            .whereType<Directory>()
            .map((directory) => directory.path)
            .where(_isAndroidNdk)
            .toList()
          ..sort(_compareNdkVersions);
    if (installed.isNotEmpty) return installed.first;
  }

  final bundledNdk = '$sdkRoot/ndk-bundle';
  return _isAndroidNdk(bundledNdk) ? bundledNdk : null;
}

bool _isAndroidNdk(String path) =>
    File('$path/build/cmake/android.toolchain.cmake').existsSync();

int _compareNdkVersions(String left, String right) {
  final leftParts = _versionParts(left);
  final rightParts = _versionParts(right);
  final partCount = leftParts.length > rightParts.length
      ? leftParts.length
      : rightParts.length;
  for (var index = 0; index < partCount; index++) {
    final leftPart = index < leftParts.length ? leftParts[index] : 0;
    final rightPart = index < rightParts.length ? rightParts[index] : 0;
    final comparison = rightPart.compareTo(leftPart);
    if (comparison != 0) return comparison;
  }
  return 0;
}

List<int> _versionParts(String path) =>
    path.split(Platform.pathSeparator).last.split('.').map((part) {
      final numericPart = int.tryParse(part.replaceAll(RegExp(r'\D.*$'), ''));
      return numericPart ?? 0;
    }).toList();
