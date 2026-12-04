/// Models returned by MiMo's authenticated /models catalog.
final class MimoTtsModel {
  const MimoTtsModel(this.id);

  final String id;

  String? get unavailableReason => mimoTtsModelUnavailableReason(id);

  static List<MimoTtsModel> parseCatalog(Map<String, dynamic> json) {
    final data = json['data'];
    if (data is! List) throw const FormatException('缺少模型列表');
    final models = <String, MimoTtsModel>{};
    for (final item in data) {
      if (item is! Map<String, dynamic>) continue;
      final id = item['id'];
      // The official catalog exposes IDs, not modality metadata. Keep the
      // documented TTS family, including future versions, without a fixed list.
      if (id is! String ||
          !isMimoTtsModelId(id) ||
          !id.toLowerCase().split(RegExp(r'[-_./]')).contains('tts')) {
        continue;
      }
      models.putIfAbsent(id, () => MimoTtsModel(id));
    }
    return List.unmodifiable(models.values);
  }
}

bool isMimoTtsModelId(String id) =>
    id.trim() == id &&
    RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._/:-]{0,127}$').hasMatch(id);

/// These model families require inputs that the preset-voice flow cannot send.
String? mimoTtsModelUnavailableReason(String id) {
  if (id.toLowerCase().endsWith('-voiceclone')) {
    return '需要参考音频，当前预置音色朗读不适用';
  }
  if (id.toLowerCase().endsWith('-voicedesign')) {
    return '需要音色描述，当前预置音色朗读不适用';
  }
  return null;
}
