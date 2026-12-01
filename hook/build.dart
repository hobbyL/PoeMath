import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';

import 'speech_native_build.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final cargoConfig = input.packageRoot.resolve('.cargo/config.toml');
    output.dependencies.addAll([
      cargoConfig,
      input.packageRoot.resolve('rust/offline_asr/rust-toolchain.toml'),
      input.packageRoot.resolve('rust/offline_asr/Cargo.lock'),
      input.packageRoot.resolve('hook/android.toolchain.cmake'),
    ]);
    await FlutterRustBridgeNativeAssetsBuilder(
      cratePath: 'rust/offline_asr',
      extraCargoBuildArgs: [
        '--locked',
        '--config',
        File.fromUri(cargoConfig).path,
      ],
      extraCargoEnvironmentVariables: speechCargoEnvironment(
        input.config.code,
        packageRoot: input.packageRoot,
      ),
    ).run(input: input, output: output);
  });
}
