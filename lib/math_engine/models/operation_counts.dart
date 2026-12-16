import 'math_problem.dart';
import 'practice_modes.dart';

/// 一组口算的运算次数。null（由调用方表示）为沿用自动出题。
/// 拷贝并冻结输入，避免开始练习后设置变化修改本轮请求。
class OperationCounts {
  const OperationCounts._(this.values);

  factory OperationCounts(Iterable<int> values) =>
      OperationCounts.fromJson(values.toList());

  factory OperationCounts.fromJson(Object? value) {
    if (value is! List ||
        value.isEmpty ||
        value.length > 4 ||
        value.any((v) => v is! int || v < 1 || v > 4) ||
        value.toSet().length != value.length) {
      throw const FormatException('运算次数须为 1、2、3、4 中的不重复选项');
    }
    return OperationCounts._(
      List<int>.unmodifiable(List<int>.from(value)..sort()),
    );
  }

  factory OperationCounts.decode(String raw) {
    if (!RegExp(r'^[1234](,[1234])*$').hasMatch(raw)) {
      throw const FormatException('运算次数格式无效');
    }
    return OperationCounts(raw.split(',').map(int.parse));
  }

  final List<int> values;
  bool contains(int count) => values.contains(count);
  String encode() => values.join(',');
  List<int> toJson() => values;
  String get label => '${values.join('、')} 次运算';

  static Set<int> supportedForMode(ProblemMode? mode) => switch (mode) {
    ProblemMode.chain ||
    ProblemMode.withBrackets ||
    ProblemMode.mixedArithmetic ||
    ProblemMode.bracketArithmetic => const {2, 3, 4},
    ProblemMode.tableCompare => const {2},
    ProblemMode.vertical ||
    ProblemMode.tableFill ||
    ProblemMode.maxMissing ||
    ProblemMode.minMissing => const {1},
    _ => const {1, 2, 3, 4},
  };

  /// 切换题型保留交集；无交集时选择最小可用次数，调用方须显示调整。
  OperationCounts forMode(ProblemMode? mode) {
    final supported = supportedForMode(mode);
    final kept = values.where(supported.contains).toList();
    return OperationCounts(kept.isEmpty ? [supported.first] : kept);
  }

  static Set<int> supportedForModes(PracticeModes? modes) => modes == null
      ? supportedForMode(null)
      : {for (final mode in modes.values) ...supportedForMode(mode)};

  /// 步数选项只约束可变题型；共同选项确保每个可变题型都能按选择出题。
  /// 空集合表示所选题型均为固定步数，无需显示步数控件。
  static Set<int> configurableForModes(PracticeModes? modes) {
    if (modes == null) return supportedForMode(null);
    Set<int>? counts;
    for (final mode in modes.values) {
      final allowed = supportedForMode(mode);
      if (allowed.length == 1) continue;
      counts = counts == null ? allowed.toSet() : counts.intersection(allowed);
    }
    return counts ?? const {};
  }

  /// 新练习只保留可变题型的步数，不因固定题型而补选 1 步或 2 步。
  OperationCounts forModes(PracticeModes? modes) {
    if (modes == null) return forMode(null);
    final supported = configurableForModes(modes);
    if (supported.isEmpty) return OperationCounts(supportedForModes(modes));
    final kept = values.where(supported.contains).toList();
    return OperationCounts(kept.isEmpty ? [supported.first] : kept);
  }

  /// 兼容旧草稿中一并保存的固定步数，仍要求每个可变题型有适用步数。
  bool isCompatibleWithModes(PracticeModes modes) {
    if (!values.every(supportedForModes(modes).contains)) return false;
    return modes.values.every((mode) {
      final allowed = supportedForMode(mode);
      return allowed.length == 1 || values.any(allowed.contains);
    });
  }

  /// 固定题型使用自身步数，可变题型才筛选用户选择。
  List<int> valuesForMode(ProblemMode? mode) {
    final allowed = supportedForMode(mode);
    return allowed.length == 1
        ? [allowed.single]
        : values.where(allowed.contains).toList();
  }

  @override
  bool operator ==(Object other) =>
      other is OperationCounts && encode() == other.encode();

  @override
  int get hashCode => Object.hashAll(values);
}
