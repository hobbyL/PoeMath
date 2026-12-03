import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:poemath/domain/pet/pet_assets.dart';

class PetAssetFixture {
  PetAssetFixture({
    this.version = 'test-v1',
    String? extraPath,
    bool badChunkHash = false,
    bool directionalMovement = false,
    bool idleActions = false,
  }) {
    final image = File('assets/pets/previews/tiger-juvenile-adventure.webp')
        .readAsBytesSync();
    Map<String, Object> pose(int frame, int ms) => {
      'sheet': '$identity/move',
      'frame': frame,
      'ms': ms,
    };
    final plan = <String, Object>{
      'identity': identity,
      'action': 'move',
      'fromState': 'idle',
      'endState': 'idle',
      'enter': [pose(0, 20)],
      'cycle': [pose(1, 30), pose(0, 30)],
      'exit': [pose(1, 40)],
      'endpoint': pose(1, 40),
      'cycles': 2,
      'repeatable': true,
    };
    metadata = {
      'schemaVersion': 1,
      'id': id,
      'version': version,
      'status': 'draft',
      'identities': {
        identity: {
          'preview': pose(0, 1),
          'bindings': {
            'idle': {'idle': '$identity/move/idle'},
            'move': {'idle': '$identity/move/idle'},
          },
        },
      },
      'sheets': {
        '$identity/move': {
          'frameSize': 256,
          'frameCount': 2,
          'chunks': [
            for (var i = 0; i < 2; i++)
              {
                'path': 'images/move-$i.webp',
                'bytes': image.length,
                'sha256': badChunkHash
                    ? '0' * 64
                    : sha256.convert(image).toString(),
                'firstFrame': i,
                'frameCount': 1,
                'columns': 1,
                'width': 256,
                'height': 256,
                'decodedBytes': 256 * 256 * 4,
              },
          ],
        },
      },
      'plans': {'$identity/move/idle': plan},
    };
    if (directionalMovement) {
      final sheets = metadata['sheets']! as Map<String, Object>;
      final plans = metadata['plans']! as Map<String, Object>;
      final identities = metadata['identities']! as Map<String, Object>;
      final binding = identities[identity]! as Map<String, Object>;
      final actions = binding['bindings']! as Map<String, Object>;
      for (final action in ['moveFront', 'moveBack']) {
        final sheet = jsonDecode(
          jsonEncode(sheets['$identity/move']),
        ) as Map<String, dynamic>;
        for (final chunk in sheet['chunks'] as List) {
          chunk['path'] = (chunk['path'] as String).replaceFirst(
            'move-',
            '$action-',
          );
        }
        sheets['$identity/$action'] = Map<String, Object>.from(sheet);
        final variant = jsonDecode(jsonEncode(plan)) as Map<String, dynamic>;
        variant['action'] = action;
        for (final section in ['enter', 'cycle', 'exit']) {
          for (final pose in variant[section] as List) {
            pose['sheet'] = '$identity/$action';
          }
        }
        variant['endpoint']['sheet'] = '$identity/$action';
        plans['$identity/$action/idle'] = Map<String, Object>.from(variant);
        actions[action] = {'idle': '$identity/$action/idle'};
      }
    }
    if (idleActions) {
      final plans = metadata['plans']! as Map<String, Object>;
      final identities = metadata['identities']! as Map<String, Object>;
      final binding = identities[identity]! as Map<String, Object>;
      final actions = binding['bindings']! as Map<String, Object>;
      for (final action in [
        'move',
        'greet',
        'affection',
        'sit',
        'lieDown',
        'yawn',
        'sleep',
        'wake',
        'stand',
        'soothe',
        'expression',
        'jump',
        'roll',
        'turn',
      ]) {
        actions[action] = <String, String>{};
        for (final state in ['idle', 'resting', 'sleeping', 'sad']) {
          final variant = jsonDecode(jsonEncode(plan)) as Map<String, dynamic>;
          variant['action'] = action;
          variant['fromState'] = state;
          variant['endState'] = switch (action) {
            'sleep' => 'sleeping',
            'sit' || 'lieDown' || 'yawn' => 'resting',
            'expression' => 'sad',
            _ => 'idle',
          };
          final key = '$identity/$action/$state';
          plans[key] = Map<String, Object>.from(variant);
          (actions[action]! as Map<String, String>)[state] = key;
        }
      }
    }
    final archive = Archive()
      ..add(ArchiveFile.string('pack.json', jsonEncode(metadata)));
    final allSheets = metadata['sheets']! as Map<String, Object>;
    for (final raw in allSheets.values) {
      final sheet = raw as Map;
      for (final chunk in sheet['chunks'] as List) {
        archive.add(ArchiveFile.bytes(chunk['path'] as String, image));
      }
    }
    if (extraPath != null) {
      archive.add(ArchiveFile.string(extraPath, 'outside'));
    }
    bytes = ZipEncoder().encode(archive);
    manifest = PetAssetManifest.decode(
      jsonEncode({
        'schemaVersion': 1,
        'version': version,
        'status': 'draft',
        'previews': {
          identity: {
            'path': 'previews/tiger.webp',
            'bytes': image.length,
            'sha256': sha256.convert(image).toString(),
            'width': 256,
            'height': 256,
          },
        },
        'packs': {
          id: {
            'path': 'packs/tiger.zip',
            'bytes': bytes.length,
            'sha256': sha256.convert(bytes).toString(),
            'entryCount': archive.length,
            'expandedBytes': archive.fold<int>(0, (n, f) => n + f.size),
            'identities': [identity],
            'dependencies': <String>[],
          },
        },
      }),
    );
  }
  static const identity = 'tiger/juvenile/adventure', id = 'tiger/adventure';
  final String version;
  late final Map<String, Object> metadata;
  late final List<int> bytes;
  late final PetAssetManifest manifest;
  PetAnimationPack get pack =>
      PetAnimationPack.decode(jsonEncode(metadata), id: id, version: version);
}
