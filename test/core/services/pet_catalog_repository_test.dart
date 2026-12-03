import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/pet_catalog_repository.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_assets.dart';

void main() {
  late Directory directory;
  late List<int> seed;
  late SimpleKeyPair keyPair;
  late String publicKeyHex;
  late List<int> manifestBytes;
  late List<int> catalogBytes;
  late List<int> pointerBytes;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('pet-catalog-test-');
    seed = List<int>.generate(32, (index) => index + 1);
    keyPair = await Ed25519().newKeyPairFromSeed(seed);
    final publicKey = await keyPair.extractPublicKey();
    publicKeyHex = publicKey.bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    manifestBytes = await File('assets/pets/manifest.json').readAsBytes();
    catalogBytes = _catalogBytes(1);
    pointerBytes = await _pointer(1, catalogBytes, manifestBytes, keyPair);
  });

  tearDown(() async => directory.delete(recursive: true));

  test('验签、核对快照摘要并原子缓存动态目录', () async {
    final requests = <String>[];
    final repository = _repository(
      directory,
      publicKeyHex,
      MockClient((request) async {
        requests.add(request.url.path);
        return switch (request.url.path) {
          '/root/catalog/pointer.json' => http.Response.bytes(
            pointerBytes,
            200,
          ),
          '/root/catalog/generations/1/catalog.json' => http.Response.bytes(
            catalogBytes,
            200,
          ),
          '/root/catalog/generations/1/manifest.json' => http.Response.bytes(
            manifestBytes,
            200,
          ),
          _ => http.Response('', 404),
        };
      }),
    );
    addTearDown(repository.dispose);
    final bootstrap = await repository.load();
    expect(bootstrap.generation, 0);
    final bootstrapManifest = PetAssetManifest.decode(
      utf8.decode(manifestBytes),
    );
    expect(
      repository.assetBaseUrl,
      'https://assets.example/root/${bootstrapManifest.version}/',
    );
    await repository.refresh();
    expect(repository.current!.generation, 1);
    expect(
      repository.assetBaseUrl,
      'https://assets.example/root/catalog/generations/1/',
    );
    expect(repository.current!.speciesById.containsKey('tiger'), isTrue);
    expect(requests, contains('/root/catalog/generations/1/catalog.json'));
    expect(
      await File('${directory.path}/pet-catalog/active-catalog.json').exists(),
      isTrue,
    );
  });

  test('篡改内容或较旧指针不会覆盖已验证缓存', () async {
    final repository = _repository(
      directory,
      publicKeyHex,
      MockClient(
        (request) async => switch (request.url.path) {
          '/root/catalog/pointer.json' => http.Response.bytes(
            pointerBytes,
            200,
          ),
          '/root/catalog/generations/1/catalog.json' => http.Response.bytes(
            catalogBytes,
            200,
          ),
          '/root/catalog/generations/1/manifest.json' => http.Response.bytes(
            manifestBytes,
            200,
          ),
          _ => http.Response('', 404),
        },
      ),
    );
    addTearDown(repository.dispose);
    await repository.load();
    await repository.refresh();
    final acceptedName = repository.current!.speciesById['tiger']!.displayName;

    final oldPointer = await _pointer(0, catalogBytes, manifestBytes, keyPair);
    final replay = _repository(
      directory,
      publicKeyHex,
      MockClient((request) async => http.Response.bytes(oldPointer, 200)),
    );
    addTearDown(replay.dispose);
    expect((await replay.load()).generation, 1);
    await replay.refresh();
    expect(replay.current!.speciesById['tiger']!.displayName, acceptedName);

    final damaged = [...catalogBytes];
    damaged[20] ^= 1;
    final badHashPointer = await _pointer(2, damaged, manifestBytes, keyPair);
    final tampered = _repository(
      directory,
      publicKeyHex,
      MockClient(
        (request) async => switch (request.url.path) {
          '/root/catalog/pointer.json' => http.Response.bytes(
            badHashPointer,
            200,
          ),
          '/root/catalog/generations/2/catalog.json' => http.Response.bytes(
            damaged,
            200,
          ),
          '/root/catalog/generations/2/manifest.json' => http.Response.bytes(
            manifestBytes,
            200,
          ),
          _ => http.Response('', 404),
        },
      ),
    );
    addTearDown(tampered.dispose);
    expect((await tampered.load()).generation, 1);
    await tampered.refresh();
    expect(tampered.current!.generation, 1);
    expect(tampered.current!.speciesById['tiger']!.displayName, acceptedName);
  });
}

PetCatalogRepository _repository(
  Directory directory,
  String publicKeyHex,
  http.Client client,
) => PetCatalogRepository(
  baseUrl: 'https://assets.example/root/',
  publicKeyHex: publicKeyHex,
  directoryProvider: () async => directory,
  clientFactory: () => client,
);

List<int> _catalogBytes(int generation) => utf8.encode(
  jsonEncode({
    'schemaVersion': 1,
    'generation': generation,
    'minimumClientCapability': 1,
    'species': [
      for (final species in PetSpecies.values)
        {
          'id': species.id,
          'displayName': species.displayName,
          'priceInStars': 100,
          'isListed': true,
          'movementStyle': switch (species) {
            PetSpecies.dragon || PetSpecies.phoenix => 'flight',
            PetSpecies.rooster => 'shortFlight',
            PetSpecies.snake => 'slither',
            _ => 'ground',
          },
          'actionLabels': <String, String>{},
        },
    ],
    'skins': [
      for (final skin in PetSkin.values)
        {
          'id': skin.id,
          'displayName': skin.displayName,
          'priceInStars': skin.priceInStars,
          'isListed': true,
        },
    ],
  }),
);

Future<List<int>> _pointer(
  int generation,
  List<int> catalog,
  List<int> manifest,
  KeyPair keyPair,
) async {
  final payload = utf8.encode(
    jsonEncode({
      'schemaVersion': 1,
      'generation': generation,
      'catalogSha256': sha256.convert(catalog).toString(),
      'manifestSha256': sha256.convert(manifest).toString(),
    }),
  );
  final signature = await Ed25519().sign(payload, keyPair: keyPair);
  return utf8.encode(
    jsonEncode({
      'payload': base64Url.encode(payload).replaceAll('=', ''),
      'signature': base64Url.encode(signature.bytes).replaceAll('=', ''),
    }),
  );
}
