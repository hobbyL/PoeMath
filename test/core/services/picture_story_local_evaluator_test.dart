import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/picture_story_local_evaluator.dart';
import 'package:poemath/data/models/picture_story_editor_draft.dart';
import 'package:poemath/data/models/picture_story_evaluation.dart';
import 'package:poemath/data/models/picture_story_prompt.dart';

import '../../helpers/picture_story_fixture.dart';

void main() {
  test('具体事实或动作的自然变体命中即可达标，反馈引用原话且允许漏答', () {
    const answer = '猫咪在窗边看外面。其他问题我没回答。';
    final raw = PictureStoryLocalEvaluator.evaluate(
      prompt: pictureStoryFixture(),
      answer: answer,
    );
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final evaluation = PictureStoryEvaluation.parse(
      raw,
      answer: answer,
      questionCount: 2,
      requireQuestionCoverage: true,
    );

    expect(decoded['source'], 'local');
    expect(evaluation.achievementStatus, PictureStoryAchievementStatus.met);
    expect(evaluation.dimensions.first.evidence, answer);
    expect(
      evaluation.questions.every(
        (item) => item.coverage == PictureStoryQuestionCoverage.uncertain,
      ),
      isTrue,
    );
    expect(decoded['prompts'], ['小猫在哪里？', '它在做什么？']);
  });

  test('同一具体事实的口语改述可匹配，否定事实仍不通过', () {
    const fact = '女孩站在家门口，举起绿色购物袋';
    const promptFacts = [
      PictureStoryLocalEvaluationFact(fact: fact, phrases: [fact, '女孩拿着绿色购物袋']),
    ];
    final prompts = [
      pictureStoryFixture(
        sceneFacts: const [fact],
        localEvaluationFacts: promptFacts,
      ),
      // Older generated prompts have sceneFacts but no explicit fact anchors.
      pictureStoryFixture(
        sceneFacts: const [fact],
        localEvaluationFacts: const [],
      ),
    ];
    const naturalAnswer =
        '小女孩拿着一个袋子，准备送给妈妈。妈妈在接。袋子上有一个小熊。'
        '然后爸爸呢，站在旁边，妈妈的旁边。笑着看着小女孩跟妈妈的互动，'
        '他们可能现在要出门，所以拿了袋子。接口大家都看接打卡京东卡大声点啊';
    const deniedAnswer = '小女孩没有举起绿色购物袋。';
    for (final prompt in prompts) {
      final naturalEvaluation = PictureStoryEvaluation.parse(
        PictureStoryLocalEvaluator.evaluate(
          prompt: prompt,
          answer: naturalAnswer,
        ),
        answer: naturalAnswer,
        questionCount: prompt.questions.length,
      );
      expect(
        naturalEvaluation.achievementStatus,
        PictureStoryAchievementStatus.met,
        reason: prompt.localEvaluationFacts.isEmpty
            ? 'legacy sceneFacts fallback'
            : 'explicit localEvaluationFacts',
      );
      expect(naturalEvaluation.dimensions.first.evidence, '小女孩拿着一个袋子，准备送给妈妈');
      expect(
        PictureStoryAchievementStatus.fromFeedbackJson(
          PictureStoryLocalEvaluator.evaluate(
            prompt: prompt,
            answer: deniedAnswer,
          ),
        ),
        PictureStoryAchievementStatus.notMet,
      );
    }
  });

  test('短答案仍由具体图中对象决定，不按字符数直接拒绝', () {
    final raw = PictureStoryLocalEvaluator.evaluate(
      prompt: pictureStoryFixture(),
      answer: '小猫',
    );
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(raw),
      PictureStoryAchievementStatus.met,
    );
  });

  test('长答案仍能引用命中位置并通过反馈结构校验', () {
    final answer = '${List.filled(250, '我继续观察。').join()}小猫坐在窗前。';
    final raw = PictureStoryLocalEvaluator.evaluate(
      prompt: pictureStoryFixture(),
      answer: answer,
    );
    final evaluation = PictureStoryEvaluation.parse(
      raw,
      answer: answer,
      questionCount: 2,
      requireQuestionCoverage: true,
    );

    expect(evaluation.achievementStatus, PictureStoryAchievementStatus.met);
    expect(evaluation.dimensions.first.evidence, '小猫坐在窗前');
  });

  test('本地显式状态必须和画面验收项一致', () {
    final answer = '小猫坐在窗前。';
    final raw = PictureStoryLocalEvaluator.evaluate(
      prompt: pictureStoryFixture(),
      answer: answer,
    );
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    (decoded['dimensions'] as List).first['status'] = 'developing';

    expect(
      () => PictureStoryEvaluation.parse(
        jsonEncode(decoded),
        answer: answer,
        questionCount: 2,
      ),
      throwsFormatException,
    );
  });

  test('拒绝无关内容、只提泛称、机械重复和明确否定画面事实', () {
    for (final answer in [
      '我今天很开心。',
      '孩子在说话。',
      '我喜欢小猫。',
      '小猫小猫小猫小猫',
      '小猫没有坐在窗前。',
      '没有小猫坐在窗前。',
    ]) {
      final raw = PictureStoryLocalEvaluator.evaluate(
        prompt: pictureStoryFixture(),
        answer: answer,
      );
      expect(
        PictureStoryAchievementStatus.fromFeedbackJson(raw),
        PictureStoryAchievementStatus.notMet,
        reason: answer,
      );
    }
  });

  test('历史生成题没有别名时使用已有观察提示和参考表达的保守匹配', () {
    final prompt = pictureStoryFixture().copyWith(
      localEvaluationFacts: const [],
    );
    final positive = PictureStoryLocalEvaluator.evaluate(
      prompt: prompt,
      answer: '小猫坐在窗前。',
    );
    final unrelated = PictureStoryLocalEvaluator.evaluate(
      prompt: prompt,
      answer: '我喜欢小猫。',
    );

    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(positive),
      PictureStoryAchievementStatus.met,
    );
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(unrelated),
      PictureStoryAchievementStatus.notMet,
    );
  });

  test('本地事实随题目 JSON 和未改动的编辑草稿往返，观察事实变化时清除旧锚点', () {
    final prompt = pictureStoryFixture();
    final restored = PictureStoryPrompt.fromJson(prompt.toJson());
    expect(restored.sameContent(prompt), isTrue);
    expect(restored.localEvaluationFacts, hasLength(1));

    final draft = PictureStoryEditorDraft.create(
      id: prompt.id,
      profileId: 'profile',
      original: prompt,
    );
    expect(draft.toPrompt().localEvaluationFacts, hasLength(1));

    final edited = draft.copyWith(
      fields: {...draft.fields, PictureStoryEditorField.sceneFacts: '小猫在地毯上玩球'},
    );
    expect(edited.toPrompt().localEvaluationFacts, isEmpty);

    final legacyJson = prompt.toJson()..remove('localEvaluationFacts');
    expect(
      PictureStoryPrompt.fromJson(legacyJson).localEvaluationFacts,
      isEmpty,
    );
  });

  test('题目没有本地事实依据时待评估，空答案和超长答案本地拒绝', () {
    final prompt = pictureStoryFixture().copyWith(
      sceneFacts: const [],
      localEvaluationFacts: const [],
      reference: '',
    );
    final noFacts = PictureStoryLocalEvaluator.evaluate(
      prompt: prompt,
      answer: '小猫坐在窗前。',
    );
    final empty = PictureStoryLocalEvaluator.evaluate(
      prompt: pictureStoryFixture(),
      answer: '！？……',
    );
    final tooLong = PictureStoryLocalEvaluator.evaluate(
      prompt: pictureStoryFixture(),
      answer: '字' * 6001,
    );

    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(noFacts),
      PictureStoryAchievementStatus.pending,
    );
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(empty),
      PictureStoryAchievementStatus.notMet,
    );
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(tooLong),
      PictureStoryAchievementStatus.notMet,
    );
  });
}
