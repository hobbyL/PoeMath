import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/english_initiation_repository.dart';
import 'package:poemath/features/english/english_audio.dart';

final initiationCourseProvider = FutureProvider<EnglishInitiationCourse>(
  (ref) async => EnglishInitiationCourse.fromJson(
    jsonDecode(
      await rootBundle.loadString('assets/data/english_initiation.json'),
    ),
  ),
);
final _profiles = StreamProvider((ref) => ProfileScope.changes);
final _epochs = StreamProvider(
  (ref) => HiveBoxes.meta.watch(key: 'practice_draft_epoch'),
);
final initiationRepositoryProvider = Provider.autoDispose((ref) {
  ref.watch(_profiles);
  ref.watch(_epochs);
  return EnglishInitiationRepository(
    recordings: ref.watch(englishRecordingStoreProvider),
    activities: ref.watch(learningActivityRepositoryProvider),
  );
});
final _changes = StreamProvider.autoDispose.family(
  (ref, String key) => HiveBoxes.settings.watch(key: key),
);
final initiationProgressProvider = Provider.autoDispose
    .family<EnglishProgress, EnglishInitiationCourse>((ref, course) {
      final repository = ref.watch(initiationRepositoryProvider);
      ref.watch(_changes(repository.keyFor(course)));
      return repository.load(course);
    });
