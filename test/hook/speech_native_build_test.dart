import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../hook/speech_native_build.dart';

void main() {
  late Directory root;
  late Directory ndk;
  late Directory bin;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('poemath-ndk-test-');
    ndk = Directory('${root.path}/sdk with spaces/ndk/27.3');
    bin = Directory('${ndk.path}/toolchains/llvm/prebuilt/test-host/bin');
    await bin.create(recursive: true);
    final toolchain = File('${ndk.path}/build/cmake/android.toolchain.cmake');
    await toolchain.parent.create(recursive: true);
    await toolchain.writeAsString('');
  });

  tearDown(() => root.delete(recursive: true));

  CodeConfig config({
    OS os = OS.android,
    Architecture arch = Architecture.arm64,
    int api = 24,
    bool withCompiler = true,
  }) {
    final builder = BuildInputBuilder()
      ..setupShared(
        packageRoot: root.uri,
        packageName: 'poemath',
        outputDirectoryShared: root.uri.resolve('output/'),
        outputFile: root.uri.resolve('output.json'),
      )
      ..setupBuildInput();
    builder.config.setupBuild(linkingEnabled: false);
    builder.addExtension(
      CodeAssetExtension(
        targetArchitecture: arch,
        targetOS: os,
        linkModePreference: LinkModePreference.dynamic,
        cCompiler: withCompiler
            ? CCompilerConfig(
                compiler: bin.uri.resolve('clang'),
                archiver: bin.uri.resolve('llvm-ar'),
                linker: bin.uri.resolve('ld.lld'),
              )
            : null,
        android: os == OS.android ? AndroidCodeConfig(targetNdkApi: api) : null,
      ),
    );
    return builder.build().config.code;
  }

  for (final (arch, triple, abi) in [
    (Architecture.arm64, 'aarch64-linux-android', 'arm64-v8a'),
    (Architecture.x64, 'x86_64-linux-android', 'x86_64'),
  ]) {
    for (final api in [24, 26]) {
      test('$triple uses Flutter API $api for Rust and Opus', () async {
        final suffix = Platform.isWindows ? '.cmd' : '';
        final cc = File('${bin.path}/$triple$api-clang$suffix');
        final cxx = File('${bin.path}/$triple$api-clang++$suffix');
        await cc.writeAsString('');
        await cxx.writeAsString('');

        final env = speechCargoEnvironment(
          config(arch: arch, api: api),
          packageRoot: root.uri,
        );
        final key = triple.replaceAll('-', '_');
        expect(env['CC_$key'], cc.path);
        expect(env['CXX_$key'], cxx.path);
        expect(env['CARGO_TARGET_${key.toUpperCase()}_LINKER'], cc.path);
        expect(env['ANDROID_NDK'], ndk.path);
        expect(env['POEMATH_ANDROID_NDK'], ndk.path);
        expect(env['POEMATH_ANDROID_ABI'], abi);
        expect(env['POEMATH_ANDROID_API'], '$api');
        expect(
          env['CMAKE_TOOLCHAIN_FILE_$key'],
          File.fromUri(root.uri.resolve('hook/android.toolchain.cmake')).path,
        );
      });
    }
  }

  test(
    'Linux host builds do not inherit Android cross-compilation settings',
    () {
      expect(
        speechCargoEnvironment(
          config(os: OS.linux, arch: Architecture.x64, withCompiler: false),
          packageRoot: root.uri,
        ),
        isEmpty,
      );
    },
  );

  test(
    'missing API compiler fails instead of falling back to API 35',
    () async {
      final suffix = Platform.isWindows ? '.cmd' : '';
      await File('${bin.path}/aarch64-linux-android35-clang$suffix')
          .writeAsString('');
      expect(
        () => speechCargoEnvironment(config(), packageRoot: root.uri),
        throwsA(isA<StateError>()),
      );
    },
  );

  test('unsupported Android ABI is rejected before native compilation', () {
    expect(
      () => speechCargoEnvironment(
        config(arch: Architecture.arm),
        packageRoot: root.uri,
      ),
      throwsUnsupportedError,
    );
  });
}
