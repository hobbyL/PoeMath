// Checks real export packs with the same typed decoder used by the app.
// fvm dart run tools/validate_pet_runtime.dart <asset-build-directory>
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';

void main(List<String> args) {
  if (args.length != 1) {
    throw ArgumentError('Expected a candidate asset directory');
  }
  final root = args.single;
  final raw = File('$root/manifest.json').readAsBytesSync();
  late final PetAssetManifest manifest;
  final catalogFile = File('$root/catalog.json');
  if (catalogFile.existsSync()) {
    final catalogRaw = catalogFile.readAsStringSync();
    final decoded = PetCatalogSnapshot.decode(
      catalogJson: catalogRaw,
      assetManifestJson: utf8.decode(raw),
      expectedGeneration:
          (jsonDecode(catalogRaw) as Map<String, dynamic>)['generation'] as int,
    );
    manifest = decoded.assets;
  } else {
    if (sha256.convert(raw).toString() != PetAssetManifest.bundledSha256) {
      throw const FormatException(
        'Bootstrap manifest differs from the app pin',
      );
    }
    manifest = PetAssetManifest.decode(utf8.decode(raw));
  }
  var plans = 0, chunks = 0;
  for (final entry in manifest.previews.entries) {
    final descriptor = entry.value;
    final file = File('$root/${descriptor.path}');
    final bytes = file.readAsBytesSync();
    final decoded = img.decodeImage(bytes);
    if (bytes.length != descriptor.bytes ||
        sha256.convert(bytes).toString() != descriptor.sha256 ||
        decoded == null ||
        decoded.width != descriptor.width ||
        decoded.height != descriptor.height ||
        decoded.numFrames != 1) {
      throw FormatException('Preview mismatch: ${entry.key}');
    }
  }
  for (final descriptor in manifest.packs.values) {
    final file = File('$root/${descriptor.path}');
    if (file.lengthSync() != descriptor.bytes ||
        sha256.convert(file.readAsBytesSync()).toString() !=
            descriptor.sha256) {
      throw FormatException('ZIP mismatch: ${descriptor.id}');
    }
    final stream = InputFileStream(file.path);
    try {
      final archive = ZipDecoder().decodeStream(stream);
      final pack = PetAnimationPack.decode(
        utf8.decode(archive.findFile('pack.json')!.readBytes()!),
        id: descriptor.id,
        version: manifest.version,
      );
      if (pack.chunks.length + 1 != archive.length)
        throw FormatException('Extra entries: ${descriptor.id}');
      for (final chunk in pack.chunks) {
        final entry = archive.findFile(chunk.path)!;
        if (entry.size != chunk.bytes ||
            sha256.convert(entry.readBytes()!).toString() != chunk.sha256) {
          throw FormatException('Chunk mismatch: ${chunk.path}');
        }
        entry.clear();
      }
      plans += pack.plans.length;
      chunks += pack.chunks.length;
    } finally {
      stream.closeSync();
    }
  }
  stdout.writeln(
    jsonEncode({
      'version': manifest.version,
      'packs': manifest.packs.length,
      'identities': manifest.previews.length,
      'previews': manifest.previews.length,
      'plans': plans,
      'chunks': chunks,
      'valid': true,
    }),
  );
}
