import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/poem_daily_practice_progress.dart';
import 'package:poemath/domain/poem_practice_details.dart';

void main() {
  final today = DateTime(2026, 11, 27, 12);

  LearningActivity activity({
    required String id,
    required String poemId,
    required LearningActivityType type,
    required DateTime completedAt,
    String? detailsJson,
    int successfulItems = 1,
  }) => LearningActivity(
    id: id,
    profileId: 'default',
    activityType: type.name,
    totalItems: 4,
    successfulItems: successfulItems,
    starsEarned: 0,
    durationSeconds: 10,
    completedAt: completedAt,
    poemId: poemId,
    detailsJson: detailsJson,
  );

  String details(
    String mode, {
    bool targeted = false,
    String? quizType,
    double? score,
  }) => PoemPracticeDetails(
    mode: mode,
    targeted: targeted,
    quizType: quizType,
    score: score,
    lines: const [],
  ).encode();

  List<LearningActivity> fullCycle(
    String poemId,
    DateTime date, {
    String prefix = 'cycle',
  }) => [
    activity(
      id: '$prefix:recite',
      poemId: poemId,
      type: LearningActivityType.poemRecitation,
      completedAt: date,
      detailsJson: details('recite', score: 0.1),
    ),
    activity(
      id: '$prefix:quiz',
      poemId: poemId,
      type: LearningActivityType.poemQuiz,
      completedAt: date.add(const Duration(minutes: 1)),
      detailsJson: details(
        'quiz',
        quizType: PoemPracticeDetails.choiceQuizType,
        score: 0.1,
      ),
      successfulItems: 0,
    ),
    activity(
      id: '$prefix:dictation',
      poemId: poemId,
      type: LearningActivityType.poemDictation,
      completedAt: date.add(const Duration(minutes: 2)),
      detailsJson: details('dictation', score: 0.1),
      successfulItems: 0,
    ),
    activity(
      id: '$prefix:read-along',
      poemId: poemId,
      type: LearningActivityType.readAlong,
      completedAt: date.add(const Duration(minutes: 3)),
      successfulItems: 0,
    ),
  ];

  test('同诗同一本地日四项齐全才计数，低分完整结算也有效', () {
    final result = poemDailyPracticeSummary(
      activities: fullCycle('poem-a', today),
      day: today,
    );

    expect(result.spacing.countedToday, 1);
    expect(result.today, hasLength(1));
    expect(result.today.single.allModesComplete, isTrue);
    expect(result.today.single.completedModeCount, 4);
    expect(result.today.single.countedToday, isTrue);
  });

  test('跨诗词或跨日期的模式不能拼成完整周期', () {
    final activities = [
      activity(
        id: 'recite',
        poemId: 'poem-a',
        type: LearningActivityType.poemRecitation,
        completedAt: today,
        detailsJson: details('recite'),
      ),
      activity(
        id: 'quiz-next-day',
        poemId: 'poem-a',
        type: LearningActivityType.poemQuiz,
        completedAt: DateTime(2026, 11, 28),
        detailsJson: details('quiz', quizType: 'multipleChoice'),
      ),
      activity(
        id: 'dictation-other-poem',
        poemId: 'poem-b',
        type: LearningActivityType.poemDictation,
        completedAt: today,
        detailsJson: details('dictation'),
      ),
      activity(
        id: 'read-other-poem',
        poemId: 'poem-b',
        type: LearningActivityType.readAlong,
        completedAt: today,
      ),
    ];

    final result = poemDailyPracticeSummary(activities: activities, day: today);

    expect(result.spacing.countedToday, 0);
    expect(result.today, hasLength(2));
    expect(
      result.today.every((progress) => !progress.allModesComplete),
      isTrue,
    );
  });

  test('仅认可四个全诗入口，旧 quiz、错句专项和嵌入式默写不替代', () {
    final result = poemDailyPracticeSummary(
      activities: [
        activity(
          id: 'embedded-dictation',
          poemId: 'poem-a',
          type: LearningActivityType.poemRecitation,
          completedAt: today,
          detailsJson: details('reciteDictation'),
        ),
        activity(
          id: 'old-quiz',
          poemId: 'poem-a',
          type: LearningActivityType.poemQuiz,
          completedAt: today,
          detailsJson: jsonEncode({
            'v': 1,
            'mode': 'quiz',
            'targeted': false,
            'score': 1,
            'rawAnswer': null,
            'lines': <dynamic>[],
          }),
        ),
        activity(
          id: 'other-quiz-type',
          poemId: 'poem-a',
          type: LearningActivityType.poemQuiz,
          completedAt: today,
          detailsJson: details('quiz', quizType: 'chooseAuthor'),
        ),
        activity(
          id: 'targeted-dictation',
          poemId: 'poem-a',
          type: LearningActivityType.poemDictation,
          completedAt: today,
          detailsJson: details('dictation', targeted: true),
        ),
        activity(
          id: 'read-along',
          poemId: 'poem-a',
          type: LearningActivityType.readAlong,
          completedAt: today,
        ),
      ],
      day: today,
    );

    expect(result.spacing.countedToday, 0);
    expect(result.today.single.progressiveRecitationComplete, isFalse);
    expect(result.today.single.choiceQuizComplete, isFalse);
    expect(result.today.single.fullDictationComplete, isFalse);
    expect(result.today.single.readAlongComplete, isTrue);
  });

  test('规范化诗词别名合并，重复模式不重复计数', () {
    final cycle = fullCycle('poem_exp_661', today).toList()
      ..addAll(fullCycle('poem_core_004', today, prefix: 'repeat'));
    final result = poemDailyPracticeSummary(activities: cycle, day: today);

    expect(result.spacing.countedToday, 1);
    expect(result.today, hasLength(1));
    expect(result.today.single.poemId, 'poem_core_004');
    expect(result.today.single.completedModeCount, 4);
  });

  test('部分练习不启动或刷新间隔，完整周期第六天恢复计入', () {
    final activities = <LearningActivity>[
      ...fullCycle('poem-a', DateTime(2026, 11, 27), prefix: 'first'),
      activity(
        id: 'partial-1',
        poemId: 'poem-a',
        type: LearningActivityType.poemRecitation,
        completedAt: DateTime(2026, 11, 28),
        detailsJson: details('recite'),
      ),
      activity(
        id: 'partial-2',
        poemId: 'poem-a',
        type: LearningActivityType.poemQuiz,
        completedAt: DateTime(2026, 11, 29),
        detailsJson: details('quiz', quizType: 'multipleChoice'),
      ),
      activity(
        id: 'partial-3',
        poemId: 'poem-a',
        type: LearningActivityType.poemDictation,
        completedAt: DateTime(2026, 11, 30),
        detailsJson: details('dictation'),
      ),
      activity(
        id: 'partial-4',
        poemId: 'poem-a',
        type: LearningActivityType.readAlong,
        completedAt: DateTime(2026, 12, 1),
      ),
      ...fullCycle('poem-a', DateTime(2026, 12, 2), prefix: 'sixth-day'),
    ];

    final dayFive = poemDailyPracticeSummary(
      activities: activities,
      day: DateTime(2026, 12, 1),
    );
    expect(dayFive.spacing.countedToday, 0);
    expect(dayFive.spacing.hiddenContentIds, contains('poem-a'));

    final daySix = poemDailyPracticeSummary(
      activities: activities,
      day: DateTime(2026, 12, 2),
    );
    expect(daySix.spacing.countedToday, 1);
    expect(daySix.today.single.countedToday, isTrue);
  });

  test('四项齐全但仍在间隔期时显示已完成且不计入', () {
    final activities = [
      ...fullCycle('poem-a', DateTime(2026, 11, 24), prefix: 'prior'),
      ...fullCycle('poem-a', DateTime(2026, 11, 27), prefix: 'current'),
    ];
    final result = poemDailyPracticeSummary(activities: activities, day: today);

    expect(result.spacing.countedToday, 0);
    expect(result.spacing.hiddenContentIds, contains('poem-a'));
    expect(result.today.single.allModesComplete, isTrue);
    expect(result.today.single.countedToday, isFalse);
  });

  test('未来日期的活动不进入目标日 progress', () {
    final result = poemDailyPracticeSummary(
      activities: fullCycle('poem-a', DateTime(2026, 11, 28)),
      day: today,
    );

    expect(result.spacing.countedToday, 0);
    expect(result.today, isEmpty);
  });
}
