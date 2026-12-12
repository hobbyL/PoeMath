import 'dart:async';
import 'dart:convert';

import 'package:hive/hive.dart';
import 'package:poemath/data/hive/hive_boxes.dart';

abstract interface class AiGenerationRotationStore {
  Future<int> reserveWordProblemPositions({
    required String profileId,
    required int count,
  });

  Future<int> reservePictureStoryPositions({
    required String profileId,
    required int count,
  });
}

/// Persists bounded, profile-local rotation positions without reading question
/// history. The JSON string is portable through the settings backup whitelist.
class AiGenerationRotationRepository implements AiGenerationRotationStore {
  AiGenerationRotationRepository({Box<dynamic>? settings})
    : _settings = settings ?? HiveBoxes.settings;

  static const settingsKey = 'ai_generation_rotation_v1';
  static const maxCursorExclusive = 1 << 30;
  static const maxProfiles = 64;
  static const maxEncodedLength = 65536;

  static Future<void> _tail = Future<void>.value();

  final Box<dynamic> _settings;

  @override
  Future<int> reserveWordProblemPositions({
    required String profileId,
    required int count,
  }) =>
      _reserve(profileId: profileId, count: count, field: 'wordProblemCursor');

  @override
  Future<int> reservePictureStoryPositions({
    required String profileId,
    required int count,
  }) =>
      _reserve(profileId: profileId, count: count, field: 'pictureStoryCursor');

  Future<int> _reserve({
    required String profileId,
    required int count,
    required String field,
  }) {
    if (!_validProfileId(profileId) ||
        count < 1 ||
        count >= maxCursorExclusive) {
      throw ArgumentError('Invalid rotation reservation');
    }
    return _serialized(() async {
      final profiles = _decodeProfiles(_settings.get(settingsKey)) ?? {};
      final previous = profiles[profileId] ?? _emptyProfile();
      final start = previous[field] as int;
      final next = Map<String, int>.of(previous)
        ..[field] = (start + count) % maxCursorExclusive;
      profiles[profileId] = next;
      if (profiles.length > maxProfiles) {
        throw StateError('Too many profiles in AI generation rotation state');
      }
      await _settings.put(settingsKey, _encodeProfiles(profiles));
      return start;
    });
  }

  static bool accepts(Object value) => _decodeProfiles(value) != null;

  static Map<String, Map<String, int>>? _decodeProfiles(Object? value) {
    if (value is! String || value.length > maxEncodedLength) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(value);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, dynamic> ||
        decoded.length != 2 ||
        decoded['schemaVersion'] != 1 ||
        decoded['profiles'] is! Map<String, dynamic>) {
      return null;
    }
    final profiles = decoded['profiles'] as Map<String, dynamic>;
    if (profiles.length > maxProfiles) return null;
    final result = <String, Map<String, int>>{};
    for (final entry in profiles.entries) {
      if (!_validProfileId(entry.key) || entry.value is! Map<String, dynamic>) {
        return null;
      }
      final data = entry.value as Map<String, dynamic>;
      if (data.length != 2 ||
          data.keys.toSet().difference({
            'wordProblemCursor',
            'pictureStoryCursor',
          }).isNotEmpty) {
        return null;
      }
      final wordProblemCursor = data['wordProblemCursor'];
      final pictureStoryCursor = data['pictureStoryCursor'];
      if (!_validCursor(wordProblemCursor) ||
          !_validCursor(pictureStoryCursor)) {
        return null;
      }
      result[entry.key] = {
        'wordProblemCursor': wordProblemCursor as int,
        'pictureStoryCursor': pictureStoryCursor as int,
      };
    }
    return result;
  }

  static bool _validCursor(Object? value) =>
      value is int && value >= 0 && value < maxCursorExclusive;

  static bool _validProfileId(String value) =>
      value.trim().isNotEmpty &&
      value.length <= 128 &&
      value.runes.every(
        (rune) => rune >= 0x20 && !(rune >= 0x7f && rune <= 0x9f),
      );

  static Map<String, int> _emptyProfile() => {
    'wordProblemCursor': 0,
    'pictureStoryCursor': 0,
  };

  static String _encodeProfiles(Map<String, Map<String, int>> profiles) =>
      jsonEncode({'schemaVersion': 1, 'profiles': profiles});

  static Future<T> _serialized<T>(Future<T> Function() action) {
    final result = Completer<T>();
    final previous = _tail;
    final next = Completer<void>();
    _tail = next.future;
    () async {
      try {
        await previous;
        result.complete(await action());
      } on Object catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      } finally {
        next.complete();
      }
    }();
    return result.future;
  }
}
