import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/math/application/math_practice_progress_writer.dart';
import 'package:poemath/features/math/application/math_practice_settlement_service.dart';

final mathPracticeProgressWriterProvider = Provider<MathPracticeProgressWriter>(
  (ref) => MathPracticeProgressWriter(
    sessions: ref.watch(mathSessionRepositoryProvider),
    stats: ref.watch(userStatsRepositoryProvider),
    mistakes: ref.watch(mathMistakeRepositoryProvider),
  ),
);

final mathPracticeSettlementServiceProvider =
    Provider<MathPracticeSettlementService>(
      (ref) => MathPracticeSettlementService(
        sessions: ref.watch(mathSessionRepositoryProvider),
        activities: ref.watch(learningActivityRepositoryProvider),
        stats: ref.watch(userStatsRepositoryProvider),
        checkIns: ref.watch(checkInRepositoryProvider),
        achievements: ref.watch(achievementServiceProvider),
      ),
    );
