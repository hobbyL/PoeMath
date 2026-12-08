// 备份字段的基础类型、范围和路径校验；不读取或修改存储。

void validateList(
  Map<String, dynamic> data,
  String key,
  void Function(Map<String, dynamic> item, String path) validator,
) {
  if (!data.containsKey(key)) return;
  final value = data[key];
  if (value is! List<Object?>) {
    invalidField(key, '必须是 JSON 数组');
  }

  for (var index = 0; index < value.length; index++) {
    final rawItem = value[index];
    if (rawItem is! Map<Object?, Object?>) {
      invalidField('$key[$index]', '必须是 JSON 对象');
    }
    final item = <String, dynamic>{};
    for (final entry in rawItem.entries) {
      if (entry.key is! String) {
        invalidField('$key[$index]', '包含无效字段名');
      }
      item[entry.key as String] = entry.value;
    }
    validator(item, '$key[$index]');
  }
}

void validateAppliedActivityIds(Map<String, dynamic> item, String path) {
  final ids = item['appliedActivityIds'];
  if (ids != null &&
      (ids is! List ||
          ids.any((id) => id is! String || id.trim().isEmpty) ||
          ids.toSet().length != ids.length)) {
    invalidField('$path.appliedActivityIds', '必须为非空活动 ID 字符串数组');
  }
}

void validateJsonObject(Map<Object?, Object?> object, String path) {
  for (final entry in object.entries) {
    if (entry.key is! String) {
      invalidField(path, '包含无效字段名');
    }
    validateJsonValue(entry.value, '$path.${entry.key}');
  }
}

void validateJsonValue(Object? value, String path) {
  if (value == null || value is String || value is num || value is bool) {
    return;
  }
  if (value is List<Object?>) {
    for (var index = 0; index < value.length; index++) {
      validateJsonValue(value[index], '$path[$index]');
    }
    return;
  }
  if (value is Map<Object?, Object?>) {
    validateJsonObject(value, path);
    return;
  }
  invalidField(path, '不是有效的 JSON 值');
}

String requiredString(Map<String, dynamic> item, String key, String path) {
  final value = item[key];
  if (value is! String || value.isEmpty) {
    invalidField('$path.$key', '必须是非空字符串');
  }
  return value;
}

void optionalNullableString(
  Map<String, dynamic> item,
  String key,
  String path,
) {
  final value = item[key];
  if (value != null && value is! String) {
    invalidField('$path.$key', '必须是字符串或 null');
  }
}

int requiredInt(Map<String, dynamic> item, String key, String path) {
  final value = item[key];
  if (value is! int) invalidField('$path.$key', '必须是整数');
  return value;
}

void requiredNonNegativeInt(
  Map<String, dynamic> item,
  String key,
  String path,
) {
  final value = requiredInt(item, key, path);
  if (value < 0) invalidField('$path.$key', '不能为负数');
}

void optionalNonNegativeInt(
  Map<String, dynamic> item,
  String key,
  String path,
) {
  final value = item[key];
  if (value == null) return;
  if (value is! int || value < 0) {
    invalidField('$path.$key', '必须是非负整数');
  }
}

void optionalInt(
  Map<String, dynamic> item,
  String key,
  String path, {
  int? min,
  int? max,
}) {
  final value = item[key];
  if (value == null) return;
  if (value is! int ||
      (min != null && value < min) ||
      (max != null && value > max)) {
    invalidField('$path.$key', '整数超出允许范围');
  }
}

void optionalBool(Map<String, dynamic> item, String key, String path) {
  final value = item[key];
  if (value != null && value is! bool) {
    invalidField('$path.$key', '必须是布尔值');
  }
}

void optionalScore(Map<String, dynamic> item, String key, String path) {
  final value = item[key];
  if (value == null) return;
  if (value is! num || value < 0 || value > 1) {
    invalidField('$path.$key', '必须是 0.0–1.0 之间的得分或 null');
  }
}

void optionalEnumString(
  Map<String, dynamic> item,
  String key,
  String path,
  Set<String> allowed,
) {
  final value = item[key];
  // 字段缺失/null 视为「该备份导出于本字段引入之前」，直接放行，
  // 由反序列化层回退到模型默认值，与 validateOptionalDate 的缺失语义一致。
  //
  // 漏掉这一守卫会拒绝所有旧备份：`null is! String` 为 true，
  // 缺失的字段会被报成「值无效」，例如旧备份中没有 calculationMode。
  if (value == null) return;
  if (value is! String || !allowed.contains(value)) {
    invalidField('$path.$key', '不是受支持的枚举值');
  }
}

void validateOptionalDate(Map<String, dynamic> item, String key, String path) {
  final value = item[key];
  if (value == null) return;
  if (value is! String || DateTime.tryParse(value) == null) {
    invalidField('$path.$key', '必须是有效的 ISO 日期字符串或 null');
  }
}

Never invalidField(String path, String reason) {
  throw FormatException('备份字段 $path 无效：$reason');
}
