import 'dart:io';

import 'package:code_assets/code_assets.dart';

/// Uses Flutter's NDK and minimum API for both Rust linking and bundled Opus.
/// native_toolchain_rust 1.0.4 otherwise selects API 35 compiler wrappers.
Map<String, String> speechCargoEnvironment(
  CodeConfig config, {
  required Uri packageRoot,
}) {
  if (config.targetOS != OS.android) return const {};

  final (triple, abi) = switch (config.targetArchitecture) {
    Architecture.arm64 => ('aarch64-linux-android', 'arm64-v8a'),
    Architecture.x64 => ('x86_64-linux-android', 'x86_64'),
    final architecture => throw UnsupportedError(
      'Speech native assets do not support Android $architecture',
    ),
  };
  final compiler = config.cCompiler;
  if (compiler == null) {
    throw StateError('Flutter must supply an Android NDK compiler');
  }
  final bin = File.fromUri(compiler.compiler).parent;
  final ndk = bin.parent.parent.parent.parent.parent;
  final ndkToolchain = File('${ndk.path}/build/cmake/android.toolchain.cmake');
  if (!ndkToolchain.existsSync()) {
    throw StateError('Android NDK toolchain not found at ${ndkToolchain.path}');
  }

  final api = config.android.targetNdkApi;
  final suffix = Platform.isWindows ? '.cmd' : '';
  final cc = File('${bin.path}/$triple$api-clang$suffix');
  final cxx = File('${bin.path}/$triple$api-clang++$suffix');
  for (final tool in [cc, cxx]) {
    if (!tool.existsSync()) {
      throw StateError('Android API $api compiler not found at ${tool.path}');
    }
  }
  final targetKey = triple.replaceAll('-', '_');
  return {
    'ANDROID_NDK': ndk.path,
    'CC_$targetKey': cc.path,
    'CXX_$targetKey': cxx.path,
    'CARGO_TARGET_${targetKey.toUpperCase()}_LINKER': cc.path,
    'CMAKE_TOOLCHAIN_FILE_$targetKey': File.fromUri(
      packageRoot.resolve('hook/android.toolchain.cmake'),
    ).path,
    'POEMATH_ANDROID_NDK': ndk.path,
    'POEMATH_ANDROID_ABI': abi,
    'POEMATH_ANDROID_API': '$api',
  };
}
