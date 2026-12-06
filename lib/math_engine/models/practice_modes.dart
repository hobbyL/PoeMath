import 'math_problem.dart';

/// 普通口算的指定题型。null 由调用方表示综合，集合在请求创建时冻结。
class PracticeModes {
  const PracticeModes._(this.values);

  factory PracticeModes(Iterable<ProblemMode> modes) =>
      PracticeModes.fromJson(modes.map((mode) => mode.name).toList());

  factory PracticeModes.fromJson(Object? value) {
    if (value is! List ||
        value.isEmpty ||
        value.length >= ProblemMode.values.length ||
        value.any((name) => name is! String) ||
        value.toSet().length != value.length) {
      throw const FormatException('题型须为不重复的普通口算选项');
    }
    final modes = <ProblemMode>[];
    for (final name in value) {
      final mode = ProblemMode.values
          .where((mode) => mode.name == name)
          .firstOrNull;
      if (mode == null || mode == ProblemMode.vertical) {
        throw const FormatException('普通口算题型无效');
      }
      modes.add(mode);
    }
    modes.sort((a, b) => a.index.compareTo(b.index));
    return PracticeModes._(List<ProblemMode>.unmodifiable(modes));
  }

  factory PracticeModes.decode(String raw) =>
      PracticeModes.fromJson(raw.split(','));

  final List<ProblemMode> values;
  bool contains(ProblemMode mode) => values.contains(mode);
  ProblemMode? get singleMode => values.length == 1 ? values.single : null;
  String encode() => values.map((mode) => mode.name).join(',');
  List<String> toJson() => values.map((mode) => mode.name).toList();

  PracticeModes? retaining(Set<ProblemMode> supported) {
    final kept = values.where(supported.contains).toList();
    return kept.isEmpty ? null : PracticeModes(kept);
  }

  @override
  bool operator ==(Object other) =>
      other is PracticeModes && encode() == other.encode();

  @override
  int get hashCode => Object.hashAll(values);
}
