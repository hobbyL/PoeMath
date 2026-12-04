import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/models/picture_story_evaluation.dart';

import '../../helpers/picture_story_feedback_fixture.dart';

void main() {
  PictureStoryEvaluation parse(Map<String, Object?> value) =>
      PictureStoryEvaluation.parse(
        jsonEncode(value),
        answer: '孩子的表达',
        questionCount: 2,
        requireQuestionCoverage: true,
      );

  Map<String, Object?> metFixture() {
    final value = pictureStoryFeedbackFixture(answer: '孩子的表达');
    for (final item in value['dimensions'] as List) {
      final dimension = item as Map;
      dimension['status'] = 'met';
      dimension['evidence'] = '孩子的表达';
    }
    for (final item in value['questions'] as List) {
      final question = item as Map;
      question['coverage'] = 'answered';
      question['status'] = 'met';
      question['evidence'] = '孩子的表达';
    }
    return value;
  }

  test('全部维度达标且每题已回应时，代码判定为达标并随结果保存', () {
    final evaluation = parse(metFixture());
    expect(evaluation.achievementStatus, PictureStoryAchievementStatus.met);
    final saved = jsonDecode(
      evaluation.encode(answer: '孩子的表达', prompts: ['问题一', '问题二']),
    );
    expect(saved['achievementStatus'], 'met');
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(jsonEncode(saved)),
      PictureStoryAchievementStatus.met,
    );
  });

  test('明确的维度或逐题表达不足优先判为未达标', () {
    final developingDimension = metFixture();
    ((developingDimension['dimensions'] as List).first as Map)['status'] =
        'developing';
    expect(
      parse(developingDimension).achievementStatus,
      PictureStoryAchievementStatus.notMet,
    );

    final developingQuestion = metFixture();
    ((developingQuestion['questions'] as List).first as Map)['status'] =
        'developing';
    expect(
      parse(developingQuestion).achievementStatus,
      PictureStoryAchievementStatus.notMet,
    );

    final partialCoverage = metFixture();
    ((partialCoverage['questions'] as List).first as Map)['coverage'] =
        'partial';
    expect(
      parse(partialCoverage).achievementStatus,
      PictureStoryAchievementStatus.notMet,
    );

    final missingCoverage = metFixture();
    ((missingCoverage['questions'] as List).last as Map)['coverage'] =
        'missing';
    expect(
      parse(missingCoverage).achievementStatus,
      PictureStoryAchievementStatus.notMet,
    );
  });

  test('没有明确不足但存在不确定项时待评估；明确不足优先', () {
    final uncertain = metFixture();
    ((uncertain['dimensions'] as List).first as Map)['status'] = 'uncertain';
    expect(
      parse(uncertain).achievementStatus,
      PictureStoryAchievementStatus.pending,
    );

    final uncertainQuestion = metFixture();
    ((uncertainQuestion['questions'] as List).first as Map)['status'] =
        'uncertain';
    expect(
      parse(uncertainQuestion).achievementStatus,
      PictureStoryAchievementStatus.pending,
    );

    final uncertainCoverage = metFixture();
    ((uncertainCoverage['questions'] as List).first as Map)['coverage'] =
        'uncertain';
    expect(
      parse(uncertainCoverage).achievementStatus,
      PictureStoryAchievementStatus.pending,
    );

    final mixed = metFixture();
    ((mixed['dimensions'] as List).first as Map)['status'] = 'uncertain';
    ((mixed['questions'] as List).last as Map)['coverage'] = 'missing';
    expect(
      parse(mixed).achievementStatus,
      PictureStoryAchievementStatus.notMet,
    );
  });

  test('服务失败结果待评估，旧结果缺字段时不推断历史达标情况', () {
    final unavailable = unavailablePictureStoryFeedback('稍后重试');
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(unavailable),
      PictureStoryAchievementStatus.pending,
    );
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(
        jsonEncode({'source': 'vision', 'summary': '历史点评'}),
      ),
      PictureStoryAchievementStatus.unassessed,
    );
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson('{invalid'),
      PictureStoryAchievementStatus.unassessed,
    );
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(
        jsonEncode({'achievementStatus': 'unknown'}),
      ),
      PictureStoryAchievementStatus.pending,
    );
  });
}
