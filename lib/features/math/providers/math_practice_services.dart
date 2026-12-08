import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/math/application/math_practice_progress_writer.dart';
import 'package:poemath/features/math/application/math_practice_settlement_service.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/math/adventure/math_adventure_providers.dart';
import 'package:poemath/features/math/application/math_practice_controller.dart';
import 'package:poemath/features/math/practice_clock.dart';

/// 只提供工厂；控制器、计时器和草稿所有权由各页面独立持有和释放。
final mathPracticeControllerFactoryProvider =
    Provider<MathPracticeController Function(MathAdventureNode?)>(
      (ref) =>
          (node) => MathPracticeController(
            drafts: node == null
                ? PracticeDraftRepository()
                : ref.read(mathAdventureDraftRepositoryProvider)(),
            progressWriter: ref.read(mathPracticeProgressWriterProvider),
            settlementService: ref.read(mathPracticeSettlementServiceProvider),
            clock: PracticeClock(),
            adventureNode: node,
            adventure: node == null
                ? null
                : ref.read(mathAdventureRepositoryProvider),
          ),
    );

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
