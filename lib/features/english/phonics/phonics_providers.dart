import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_phonics_repository.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/english/english_audio.dart';

final phonicsCourseProvider = FutureProvider<EnglishPhonicsCourse>(
  (ref) async => EnglishPhonicsCourse.fromJson(
    jsonDecode(await rootBundle.loadString('assets/data/english_phonics.json')),
  ),
);
final _profiles = StreamProvider((ref) => ProfileScope.changes);
final _epochs = StreamProvider(
  (ref) => HiveBoxes.meta.watch(key: 'practice_draft_epoch'),
);
final _changes = StreamProvider((ref) {
  final key = ref.watch(phonicsRepositoryProvider).key;
  return HiveBoxes.settings.watch(key: key);
});
final phonicsRepositoryProvider = Provider.autoDispose((ref) {
  ref.watch(_profiles);
  ref.watch(_epochs);
  return EnglishPhonicsRepository(
    recordings: ref.watch(englishRecordingStoreProvider),
    activities: ref.watch(learningActivityRepositoryProvider),
  );
});
final phonicsProgressProvider = Provider.autoDispose<EnglishProgress>((ref) {
  ref.watch(_changes);
  return ref.watch(phonicsRepositoryProvider).load();
});
