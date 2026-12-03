import 'dart:convert';

import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_json.dart';
import 'package:poemath/domain/pet/pet_progress.dart';

/// Immutable, versioned asset metadata. No network payload is parsed by a page.
class PetAssetManifest {
  PetAssetManifest._(this.version, this.status, this.previews, this.packs);

  static const assetPath = 'assets/pets/manifest.json';
  static const bundledSha256 =
      'b7f9ff0b414a597358b47020bdc36f927cd68a3fcf73877d9dce582c3eef37b1';
  final String version;
  final String status;
  final Map<String, PetPreviewDescriptor> previews;
  final Map<String, PetPackDescriptor> packs;

  factory PetAssetManifest.decode(String json) {
    final data = _map(decodePetJson(json));
    _require(data['schemaVersion'] == 1, '不支持的资源版本');
    final version = _version(data['version']);
    final previews = _map(data['previews']).map((key, value) {
      PetAssetIdentity.parse(key);
      return MapEntry(key, PetPreviewDescriptor.fromJson(value));
    });
    final packs = _map(data['packs']).map((key, value) {
      return MapEntry(key, PetPackDescriptor.fromJson(key, value));
    });
    for (final pack in packs.values) {
      for (final dependency in pack.dependencies) {
        _require(
          packs.containsKey(dependency) &&
              dependency != pack.id &&
              packs[dependency]!.dependencies.isEmpty,
          '无效的资源依赖',
        );
      }
      _require(pack.identities.every(previews.containsKey), '缺少预览');
    }
    return PetAssetManifest._(
      version,
      _text(data['status']),
      Map.unmodifiable(previews),
      Map.unmodifiable(packs),
    );
  }
}

class PetAssetIdentity {
  const PetAssetIdentity(this.speciesId, this.stage, this.skinId);
  final String speciesId;
  final PetStage stage;
  final String skinId;
  String get key => '$speciesId/${stage.name}/$skinId';
  String get packId => '$speciesId/$skinId';
  String get previewAsset =>
      'assets/pets/previews/${key.replaceAll('/', '-')}.webp';

  @override
  bool operator ==(Object other) =>
      other is PetAssetIdentity && other.key == key;

  @override
  int get hashCode => key.hashCode;

  factory PetAssetIdentity.forExperience(String species, int xp, String skin) {
    final stage = PetProgress.stageForExperience(xp);
    return PetAssetIdentity.parse(
      '$species/${stage.name}/${stage == PetStage.egg ? 'base' : skin}',
    );
  }

  factory PetAssetIdentity.parse(String value) {
    final parts = value.split('/');
    _require(
      parts.length == 3 && PetCatalog.isSafeProductId(parts[0]),
      '无效的伙伴身份',
    );
    final stages = PetStage.values.where((e) => e.name == parts[1]);
    _require(stages.length == 1, '无效的成长阶段');
    final stage = stages.single;
    _require(
      stage == PetStage.egg
          ? parts[2] == 'base'
          : PetCatalog.isSafeProductId(parts[2]),
      '无效的皮肤',
    );
    return PetAssetIdentity(parts[0], stage, parts[2]);
  }
}

class PetAssetFile {
  const PetAssetFile(this.path, this.bytes, this.sha256);
  final String path;
  final int bytes;
  final String sha256;
  factory PetAssetFile.fromJson(Object? value) {
    final data = _map(value);
    return PetAssetFile(
      safePetAssetPath(data['path']),
      _integer(data['bytes'], 1, 12 * 1024 * 1024),
      _hash(data['sha256']),
    );
  }
}

class PetPreviewDescriptor extends PetAssetFile {
  const PetPreviewDescriptor({
    required String path,
    required int bytes,
    required String sha256,
    required this.width,
    required this.height,
  }) : super(path, bytes, sha256);

  final int width;
  final int height;
  int get decodedBytes => width * height * 4;

  factory PetPreviewDescriptor.fromJson(Object? value) {
    final data = _map(value);
    _require(
      data.keys.toSet().difference(const {
            'path',
            'bytes',
            'sha256',
            'width',
            'height',
          }).isEmpty &&
          data.keys.toSet().containsAll(const {
            'path',
            'bytes',
            'sha256',
            'width',
            'height',
          }),
      '预览字段不完整',
    );
    final file = PetAssetFile.fromJson(value);
    final width = _integer(data['width'], 1, 1024);
    final height = _integer(data['height'], 1, 1024);
    final descriptor = PetPreviewDescriptor(
      path: file.path,
      bytes: file.bytes,
      sha256: file.sha256,
      width: width,
      height: height,
    );
    _require(
      descriptor.decodedBytes <= 4 * 1024 * 1024 &&
          descriptor.path.startsWith('previews/') &&
          descriptor.path.endsWith('.webp'),
      '预览尺寸或格式无效',
    );
    return descriptor;
  }
}

class PetPackDescriptor extends PetAssetFile {
  const PetPackDescriptor({
    required this.id,
    required String path,
    required int bytes,
    required String sha256,
    required this.expandedBytes,
    required this.entryCount,
    required this.identities,
    required this.dependencies,
  }) : super(path, bytes, sha256);
  final String id;
  final int expandedBytes;
  final int entryCount;
  final List<String> identities;
  final List<String> dependencies;

  factory PetPackDescriptor.fromJson(String id, Object? value) {
    final data = _map(value);
    final file = PetAssetFile.fromJson(value);
    final identities = _strings(data['identities']);
    _require(
      identities.isNotEmpty &&
          identities.length <= 3 &&
          identities.toSet().length == identities.length &&
          identities.every((key) => PetAssetIdentity.parse(key).packId == id),
      '资源包身份不匹配',
    );
    _require(file.path.endsWith('.zip'), '无效的资源格式');
    return PetPackDescriptor(
      id: id,
      path: file.path,
      bytes: file.bytes,
      sha256: file.sha256,
      expandedBytes: _integer(data['expandedBytes'], 1, 32 * 1024 * 1024),
      entryCount: _integer(data['entryCount'], 1, 512),
      identities: List.unmodifiable(identities),
      dependencies: List.unmodifiable(_strings(data['dependencies'])),
    );
  }
}

class PetAtlasChunk extends PetAssetFile {
  const PetAtlasChunk({
    required String path,
    required int bytes,
    required String sha256,
    required this.firstFrame,
    required this.frameCount,
    required this.columns,
    required this.width,
    required this.height,
  }) : super(path, bytes, sha256);
  final int firstFrame, frameCount, columns, width, height;
  int get decodedBytes => width * height * 4;

  factory PetAtlasChunk.fromJson(Object? value, int frameSize) {
    final data = _map(value);
    final file = PetAssetFile.fromJson(value);
    final chunk = PetAtlasChunk(
      path: file.path,
      bytes: file.bytes,
      sha256: file.sha256,
      firstFrame: _integer(data['firstFrame'], 0, 255),
      frameCount: _integer(data['frameCount'], 1, 4),
      columns: _integer(data['columns'], 1, 4),
      width: _integer(data['width'], 1, 1024),
      height: _integer(data['height'], 1, 1024),
    );
    _require(
      chunk.width == chunk.columns * frameSize &&
          chunk.height ==
              (chunk.frameCount / chunk.columns).ceil() * frameSize &&
          chunk.decodedBytes <= 1024 * 1024 &&
          data['decodedBytes'] == chunk.decodedBytes &&
          file.path.startsWith('images/') &&
          file.path.endsWith('.webp'),
      '图集尺寸或格式无效',
    );
    return chunk;
  }
}

class PetAtlasSheet {
  PetAtlasSheet(this.frameSize, this.frameCount, this.chunks);
  final int frameSize, frameCount;
  final List<PetAtlasChunk> chunks;
  PetAtlasChunk chunkFor(int frame) => chunks.firstWhere(
    (c) => frame >= c.firstFrame && frame < c.firstFrame + c.frameCount,
  );
  factory PetAtlasSheet.fromJson(Object? value) {
    final data = _map(value);
    final size = _integer(data['frameSize'], 1, 256);
    final count = _integer(data['frameCount'], 1, 256);
    final chunks = _list(data['chunks'])
        .map((e) => PetAtlasChunk.fromJson(e, size))
        .toList();
    var cursor = 0;
    for (final chunk in chunks) {
      _require(chunk.firstFrame == cursor, '图集帧不连续');
      cursor += chunk.frameCount;
    }
    _require(cursor == count, '图集缺帧');
    return PetAtlasSheet(size, count, List.unmodifiable(chunks));
  }
}

class PetPose {
  const PetPose(this.sheet, this.frame, this.ms);
  final String sheet;
  final int frame, ms;
  factory PetPose.fromJson(Object? value) {
    final data = _map(value);
    return PetPose(
      _text(data['sheet']),
      _integer(data['frame'], 0, 255),
      data.containsKey('ms') ? _integer(data['ms'], 1, 10000) : 1,
    );
  }
  bool sameFrame(PetPose other) => sheet == other.sheet && frame == other.frame;
}

class PetAnimationPlan {
  PetAnimationPlan._(
    this.identity,
    this.action,
    this.fromState,
    this.endState,
    this.frames,
    this.endpoint,
    this.enter,
    this.cycle,
    this.exit,
  );
  final String identity, action, fromState, endState;
  final List<PetPose> frames;
  final PetPose endpoint;
  final List<PetPose> enter, cycle, exit;
  late final int durationMs = frames.fold(0, (sum, p) => sum + p.ms);

  /// Wall-clock sampling skips late frames, without replaying entry per loop.
  PetPose poseAt(int elapsedMs) {
    var cursor = 0;
    for (final pose in frames) {
      cursor += pose.ms;
      if (elapsedMs < cursor) return pose;
    }
    return endpoint;
  }

  factory PetAnimationPlan.fromJson(Object? value) {
    final data = _map(value);
    final frames = <PetPose>[];
    List<PetPose> section(String name) {
      final list = _list(data[name]);
      _require(list.length <= 256, '动作过长');
      return list.map(PetPose.fromJson).toList();
    }

    final enter = section('enter'),
        cycle = section('cycle'),
        exit = section('exit');
    frames.addAll(enter);
    final cycles = _integer(data['cycles'], 1, 12);
    _require(
      data['repeatable'] is bool &&
          (data['repeatable'] != true || cycle.isNotEmpty),
      '无效的循环',
    );
    for (var i = 0; i < cycles; i++) {
      frames.addAll(cycle);
    }
    frames.addAll(exit);
    final endpoint = PetPose.fromJson(data['endpoint']);
    _require(frames.isNotEmpty && frames.last.sameFrame(endpoint), '无效的收尾姿态');
    final from = _text(data['fromState']), end = _text(data['endState']);
    _require(
      const {'idle', 'resting', 'sleeping', 'sad'}.contains(from) &&
          const {
            'idle',
            'resting',
            'sleeping',
            'sad',
            'hatched',
            'hatchedPreview',
          }.contains(end),
      '无效的动作状态',
    );
    return PetAnimationPlan._(
      _text(data['identity']),
      _text(data['action']),
      from,
      end,
      List.unmodifiable(frames),
      endpoint,
      List.unmodifiable(enter),
      List.unmodifiable(cycle),
      List.unmodifiable(exit),
    );
  }
}

class PetAssetBinding {
  PetAssetBinding(this.preview, this.actions);
  final PetPose preview;
  final Map<String, Map<String, String>> actions;
}

class PetAnimationPack {
  PetAnimationPack._(
    this.id,
    this.version,
    this.sheets,
    this.identities,
    this.plans,
  );
  final String id, version;
  final Map<String, PetAtlasSheet> sheets;
  final Map<String, PetAssetBinding> identities;
  final Map<String, PetAnimationPlan> plans;
  Iterable<PetAtlasChunk> get chunks => sheets.values.expand((s) => s.chunks);
  PetAnimationPlan? plan(String identity, String action, String state) {
    final key = identities[identity]?.actions[action]?[state];
    return plans[key];
  }

  factory PetAnimationPack.decode(
    String json, {
    required String id,
    required String version,
  }) {
    final data = _map(jsonDecode(json));
    _require(
      data['schemaVersion'] == 1 &&
          data['id'] == id &&
          data['version'] == version,
      '资源包版本不匹配',
    );
    final sheets = _map(data['sheets'])
        .map((k, v) => MapEntry(k, PetAtlasSheet.fromJson(v)));
    final plans = _map(data['plans'])
        .map((k, v) => MapEntry(k, PetAnimationPlan.fromJson(v)));
    final identities = <String, PetAssetBinding>{};
    void validatePose(PetPose pose, String identity) {
      _require(
        pose.sheet.startsWith('$identity/') &&
            sheets.containsKey(pose.sheet) &&
            pose.frame < sheets[pose.sheet]!.frameCount,
        '动作引用了错误的图集',
      );
    }

    for (final entry in _map(data['identities']).entries) {
      final identity = PetAssetIdentity.parse(entry.key);
      _require(identity.packId == id, '资源包包含其他伙伴');
      final item = _map(entry.value);
      final preview = PetPose.fromJson(item['preview']);
      validatePose(preview, entry.key);
      final actions = _map(item['bindings']).map((action, raw) {
        final states = _map(raw)
            .map((state, plan) => MapEntry(state, _text(plan)));
        for (final state in states.entries) {
          final plan = plans[state.value];
          _require(
            plan != null &&
                plan.identity == entry.key &&
                plan.fromState == state.key,
            '动作映射不完整',
          );
        }
        return MapEntry(action, Map<String, String>.unmodifiable(states));
      });
      _require(actions.containsKey('idle'), '缺少静止姿态');
      identities[entry.key] = PetAssetBinding(
        preview,
        Map.unmodifiable(actions),
      );
    }
    for (final entry in sheets.entries) {
      _require(
        identities.keys.any((i) => entry.key.startsWith('$i/')),
        '图集身份不匹配',
      );
    }
    for (final entry in plans.entries) {
      final p = entry.value;
      _require(
        identities.containsKey(p.identity) &&
            entry.key == '${p.identity}/${p.action}/${p.fromState}',
        '动作身份不匹配',
      );
      for (final pose in [...p.frames, p.endpoint]) {
        validatePose(pose, p.identity);
      }
    }
    final paths = sheets.values
        .expand((s) => s.chunks)
        .map((c) => c.path)
        .toList();
    _require(paths.toSet().length == paths.length, '重复的图集路径');
    return PetAnimationPack._(
      id,
      version,
      Map.unmodifiable(sheets),
      Map.unmodifiable(identities),
      Map.unmodifiable(plans),
    );
  }
}

String safePetAssetPath(Object? value) {
  final path = _text(value);
  _require(
    RegExp(r'^[a-zA-Z0-9_./-]+$').hasMatch(path) &&
        path
            .split('/')
            .every((part) => part.isNotEmpty && part != '.' && part != '..'),
    '不安全的资源路径',
  );
  return path;
}

void _require(bool valid, String message) {
  if (!valid) throw FormatException(message);
}

Map<String, dynamic> _map(Object? value) {
  _require(value is Map<String, dynamic>, '资源数据格式错误');
  return value! as Map<String, dynamic>;
}

List<dynamic> _list(Object? value) {
  _require(value is List<dynamic>, '资源列表格式错误');
  return value! as List<dynamic>;
}

String _text(Object? value) {
  _require(value is String && value.isNotEmpty, '资源字段为空');
  return value! as String;
}

List<String> _strings(Object? value) => _list(value).map(_text).toList();
int _integer(Object? value, int min, int max) {
  _require(value is int && value >= min && value <= max, '资源数值越界');
  return value! as int;
}

String _hash(Object? value) {
  final hash = _text(value);
  _require(RegExp(r'^[0-9a-f]{64}$').hasMatch(hash), '无效的校验值');
  return hash;
}

String _version(Object? value) {
  final version = _text(value);
  _require(RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(version), '无效的版本号');
  return version;
}
