import 'dart:convert';

/// JSON decoder that rejects duplicate object keys instead of silently taking
/// the last value. Catalog and asset signatures protect bytes, while this
/// removes cross-runtime ambiguity from those signed bytes.
Object? decodePetJson(String source) => _PetJsonParser(source).decode();

class _PetJsonParser {
  _PetJsonParser(this.source);
  final String source;
  int _offset = 0;

  Object? decode() {
    final result = _value();
    _space();
    if (_offset != source.length) throw const FormatException('JSON 尾部包含多余内容');
    return result;
  }

  Object? _value() {
    _space();
    if (_offset >= source.length) throw const FormatException('JSON 内容不完整');
    return switch (source.codeUnitAt(_offset)) {
      0x7b => _object(),
      0x5b => _array(),
      0x22 => _string(),
      _ => _primitive(),
    };
  }

  Map<String, Object?> _object() {
    _offset++;
    _space();
    final result = <String, Object?>{};
    if (_take(0x7d)) return result;
    while (true) {
      _space();
      if (_offset >= source.length || source.codeUnitAt(_offset) != 0x22) {
        throw const FormatException('JSON 对象键必须是字符串');
      }
      final key = _string();
      if (result.containsKey(key)) throw FormatException('JSON 字段重复：$key');
      _space();
      if (!_take(0x3a)) throw const FormatException('JSON 对象缺少冒号');
      result[key] = _value();
      _space();
      if (_take(0x7d)) return result;
      if (!_take(0x2c)) throw const FormatException('JSON 对象分隔符无效');
    }
  }

  List<Object?> _array() {
    _offset++;
    _space();
    final result = <Object?>[];
    if (_take(0x5d)) return result;
    while (true) {
      result.add(_value());
      _space();
      if (_take(0x5d)) return result;
      if (!_take(0x2c)) throw const FormatException('JSON 数组分隔符无效');
    }
  }

  String _string() {
    final start = _offset;
    _offset++;
    var escaped = false;
    while (_offset < source.length) {
      final unit = source.codeUnitAt(_offset++);
      if (escaped) {
        escaped = false;
      } else if (unit == 0x5c) {
        escaped = true;
      } else if (unit == 0x22) {
        return jsonDecode(source.substring(start, _offset)) as String;
      }
    }
    throw const FormatException('JSON 字符串未结束');
  }

  Object? _primitive() {
    final start = _offset;
    while (_offset < source.length &&
        !const {
          0x20,
          0x09,
          0x0a,
          0x0d,
          0x2c,
          0x5d,
          0x7d,
        }.contains(source.codeUnitAt(_offset))) {
      _offset++;
    }
    if (start == _offset) throw const FormatException('JSON 值无效');
    return jsonDecode(source.substring(start, _offset));
  }

  void _space() {
    while (_offset < source.length &&
        const {0x20, 0x09, 0x0a, 0x0d}.contains(source.codeUnitAt(_offset))) {
      _offset++;
    }
  }

  bool _take(int expected) {
    if (_offset >= source.length || source.codeUnitAt(_offset) != expected) {
      return false;
    }
    _offset++;
    return true;
  }
}
