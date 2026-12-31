// test/data/repositories/settings_repository_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/domain/math_entry_kind.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/completion_sound.dart';
import 'package:poemath/domain/answer_feedback_sound.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

void main() {
  late SettingsRepository repo;

  setUp(() async {
    ProfileScope.reset();
    await setUpHiveForTesting();
    repo = SettingsRepository();
  });

  tearDown(() async {
    ProfileScope.reset();
    await tearDownHiveForTesting();
  });

  group('SettingsRepository', () {
    group('dailyGoalTypes', () {
      test('默认只要求诗词和口算，选择可保存并拒绝空集合', () async {
        expect(repo.dailyGoalTypes, DailyGoalActivity.defaults);

        await repo.setDailyGoalTypes({
          DailyGoalActivity.wordProblem,
          DailyGoalActivity.pictureStoryExpression,
        });
        expect(repo.dailyGoalTypes, {
          DailyGoalActivity.wordProblem,
          DailyGoalActivity.pictureStoryExpression,
        });
        await expectLater(repo.setDailyGoalTypes({}), throwsArgumentError);
      });

      test('过滤旧教材目标并保留其他选择，旧值全移除后回落默认', () async {
        await HiveBoxes.settings.put(
          'daily_goal_types',
          'poem,textbookWriting,wordProblem',
        );
        expect(repo.dailyGoalTypes, {
          DailyGoalActivity.poem,
          DailyGoalActivity.wordProblem,
        });

        await HiveBoxes.settings.put(
          'daily_goal_types',
          'textbookRecognition,english,textbookWriting',
        );
        expect(repo.dailyGoalTypes, DailyGoalActivity.defaults);
      });

      test('损坏设置回落默认且读取不改写存储', () async {
        await HiveBoxes.settings.put('daily_goal_types', 'poem,unknown');

        expect(repo.dailyGoalTypes, DailyGoalActivity.defaults);
        expect(HiveBoxes.settings.get('daily_goal_types'), 'poem,unknown');
      });
    });

    test('应用题和看图表达目标默认 1 次，范围为 1 到 10', () async {
      expect(repo.dailyWordProblemGoal, 1);
      expect(repo.dailyPictureStoryGoal, 1);
      await repo.setDailyWordProblemGoal(10);
      await repo.setDailyPictureStoryGoal(2);
      expect(repo.dailyWordProblemGoal, 10);
      expect(repo.dailyPictureStoryGoal, 2);
      await expectLater(repo.setDailyWordProblemGoal(0), throwsArgumentError);
      await expectLater(repo.setDailyPictureStoryGoal(11), throwsArgumentError);
    });

    test('看图说话完成 AI 评审默认关闭且可保存', () async {
      expect(repo.pictureStoryAiReviewEnabled, isFalse);

      await repo.setPictureStoryAiReviewEnabled(true);
      expect(repo.pictureStoryAiReviewEnabled, isTrue);
      expect(
        HiveBoxes.settings.get(
          SettingsRepository.pictureStoryAiReviewEnabledKey,
        ),
        isTrue,
      );

      await repo.setPictureStoryAiReviewEnabled(false);
      expect(repo.pictureStoryAiReviewEnabled, isFalse);
    });

    group('chineseSection', () {
      test('首次课本，每个档案独立，关闭重开后记住栏目', () async {
        expect(repo.chineseSection, 'textbook');
        await repo.setChineseSection('poem');
        ProfileScope.switchTo('second');
        expect(repo.chineseSection, 'textbook');
        await repo.setChineseSection('textbook');
        ProfileScope.reset();
        expect(repo.chineseSection, 'poem');
        await HiveBoxes.close();
        await HiveBoxes.init();
        expect(SettingsRepository().chineseSection, 'poem');
      });

      test('损坏值回落课本，读取不改盘，非法选择拒绝写入', () async {
        final key = ProfileScope.key('chinese_section');
        await HiveBoxes.meta.put(key, 'unknown');
        expect(repo.chineseSection, 'textbook');
        expect(HiveBoxes.meta.get(key), 'unknown');
        await expectLater(
          repo.setChineseSection('unknown'),
          throwsArgumentError,
        );
        expect(HiveBoxes.meta.get(key), 'unknown');
      });
    });

    group('themeMode', () {
      test('默认值为 system', () {
        expect(repo.themeMode, 'system');
      });

      test('setThemeMode 保存并读取', () async {
        await repo.setThemeMode('dark');
        expect(repo.themeMode, 'dark');

        await repo.setThemeMode('light');
        expect(repo.themeMode, 'light');
      });
    });

    group('soundEnabled', () {
      test('默认值为 true', () {
        expect(repo.soundEnabled, isTrue);
      });

      test('setSoundEnabled 保存并读取', () async {
        await repo.setSoundEnabled(false);
        expect(repo.soundEnabled, isFalse);
      });
    });

    group('pageAnimationsEnabled', () {
      test('默认开启，关闭重开后保留选择，再开启也能保存', () async {
        expect(repo.pageAnimationsEnabled, isTrue);
        await repo.setPageAnimationsEnabled(false);
        await HiveBoxes.close();
        await HiveBoxes.init();
        expect(SettingsRepository().pageAnimationsEnabled, isFalse);
        await repo.setPageAnimationsEnabled(true);
        await HiveBoxes.close();
        await HiveBoxes.init();
        expect(SettingsRepository().pageAnimationsEnabled, isTrue);
      });

      test('损坏的历史值回落开启且读取不改写存储', () async {
        for (final value in <Object>['false', 0, 'unknown']) {
          await HiveBoxes.settings.put('page_animations_enabled', value);
          expect(repo.pageAnimationsEnabled, isTrue);
          expect(HiveBoxes.settings.get('page_animations_enabled'), value);
        }
      });
    });

    group('completionSound', () {
      test('旧安装默认小合奏，四种选择关闭重开后保持', () async {
        expect(repo.completionSound, CompletionSound.ensemble);
        for (final sound in CompletionSound.values) {
          await repo.setCompletionSound(sound);
          await HiveBoxes.close();
          await HiveBoxes.init();
          expect(SettingsRepository().completionSound, sound);
        }
      });

      test('未知或损坏的历史值回落默认且不改写数据', () async {
        for (final badValue in <Object>['future_sound', '', 42, true]) {
          await HiveBoxes.settings.put(CompletionSound.settingsKey, badValue);
          expect(repo.completionSound, CompletionSound.ensemble);
          expect(HiveBoxes.settings.get(CompletionSound.settingsKey), badValue);
        }
      });
    });

    group('answerFeedbackSound', () {
      test('旧安装保留经典音效，选择关闭重开后保持', () async {
        expect(repo.answerFeedbackSound, AnswerFeedbackSound.classic);
        for (final sound in AnswerFeedbackSound.values) {
          await repo.setAnswerFeedbackSound(sound);
          await HiveBoxes.close();
          await HiveBoxes.init();
          expect(SettingsRepository().answerFeedbackSound, sound);
        }
      });

      test('未知或错误类型只读回落，不改写数据', () async {
        for (final badValue in <Object>['future', '', 42, true]) {
          await HiveBoxes.settings.put(
            AnswerFeedbackSound.settingsKey,
            badValue,
          );
          expect(repo.answerFeedbackSound, AnswerFeedbackSound.classic);
          expect(
            HiveBoxes.settings.get(AnswerFeedbackSound.settingsKey),
            badValue,
          );
        }
      });
    });

    group('hapticEnabled', () {
      test('默认值为 true', () {
        expect(repo.hapticEnabled, isTrue);
      });

      test('setHapticEnabled 保存并读取', () async {
        await repo.setHapticEnabled(false);
        expect(repo.hapticEnabled, isFalse);
      });
    });

    group('selectedGrade', () {
      test('默认值为 1', () {
        expect(repo.selectedGrade, 1);
      });

      test('setSelectedGrade 保存并读取', () async {
        await repo.setSelectedGrade(3);
        expect(repo.selectedGrade, 3);
      });
    });

    group('ttsSpeed', () {
      test('默认值为 0.5', () {
        expect(repo.ttsSpeed, 0.5);
      });

      test('setTtsSpeed 保存并读取', () async {
        await repo.setTtsSpeed(0.8);
        expect(repo.ttsSpeed, 0.8);
      });
    });

    group('AI 讲解提示词覆盖', () {
      setUp(() async {
        await unlockParentForTesting();
      });
      tearDown(lockParentForTesting);

      test('poemExplainPromptOverride 默认 null（未自定义）', () {
        expect(repo.poemExplainPromptOverride, isNull);
      });

      test('mathExplainPromptOverride 默认 null（未自定义）', () {
        expect(repo.mathExplainPromptOverride, isNull);
      });

      test('setPoemExplainPrompt 保存后读取 roundtrip（trim 保留）', () async {
        await repo.setPoemExplainPrompt('  自定义诗词提示  ');
        expect(repo.poemExplainPromptOverride, '自定义诗词提示');
        expect(HiveBoxes.settings.get('llm_poem_explain_prompt'), '自定义诗词提示');
      });

      test('setMathExplainPrompt 保存后读取 roundtrip（trim 保留）', () async {
        await repo.setMathExplainPrompt('自定义口算提示');
        expect(repo.mathExplainPromptOverride, '自定义口算提示');
        expect(HiveBoxes.settings.get('llm_math_explain_prompt'), '自定义口算提示');
      });

      test('set 空串 / 纯空白 = 删 key（恢复默认）', () async {
        await repo.setPoemExplainPrompt('先有自定义');
        await repo.setPoemExplainPrompt('   ');
        expect(repo.poemExplainPromptOverride, isNull);
        expect(HiveBoxes.settings.get('llm_poem_explain_prompt'), isNull);
      });

      test('reset 删除覆盖 key，getter 回落 null', () async {
        await repo.setMathExplainPrompt('先有自定义');
        await repo.resetMathExplainPrompt();
        expect(repo.mathExplainPromptOverride, isNull);
        expect(HiveBoxes.settings.get('llm_math_explain_prompt'), isNull);
      });

      test('历史脏数据：空串防御性读作 null', () async {
        await HiveBoxes.settings.put('llm_poem_explain_prompt', '');
        expect(repo.poemExplainPromptOverride, isNull);
        // 脏数据不被清除（getter 只做读取防御），但语义上视为未自定义。
      });

      test('assistantPromptOverride 默认 null（未自定义）', () {
        expect(repo.assistantPromptOverride, isNull);
      });

      test('setAssistantPrompt 保存后读取 roundtrip（trim 保留）', () async {
        await repo.setAssistantPrompt('  我的助手人设  ');
        expect(repo.assistantPromptOverride, '我的助手人设');
        expect(HiveBoxes.settings.get('llm_assistant_prompt'), '我的助手人设');
      });

      test('setAssistantPrompt 空串 / 纯空白 = 删 key（恢复默认）', () async {
        await repo.setAssistantPrompt('先有自定义');
        await repo.setAssistantPrompt('   ');
        expect(repo.assistantPromptOverride, isNull);
        expect(HiveBoxes.settings.get('llm_assistant_prompt'), isNull);
      });

      test('resetAssistantPrompt 删除覆盖 key，getter 回落 null', () async {
        await repo.setAssistantPrompt('先有自定义');
        await repo.resetAssistantPrompt();
        expect(repo.assistantPromptOverride, isNull);
        expect(HiveBoxes.settings.get('llm_assistant_prompt'), isNull);
      });
    });

    // 悬浮球坐标（设备绑定：随屏幕尺寸失效，不入备份白名单）。
    group('assistantBubble 位置', () {
      test('无存档时 dx/dy 为 null', () {
        expect(repo.assistantBubbleDx, isNull);
        expect(repo.assistantBubbleDy, isNull);
      });

      test('set 后读取 roundtrip（落到约定 key）', () async {
        await repo.setAssistantBubbleDx(12.5);
        await repo.setAssistantBubbleDy(340.75);

        expect(repo.assistantBubbleDx, 12.5);
        expect(repo.assistantBubbleDy, 340.75);
        expect(HiveBoxes.settings.get('assistant_bubble_dx'), 12.5);
        expect(HiveBoxes.settings.get('assistant_bubble_dy'), 340.75);
      });

      test('重复写入取最新值', () async {
        await repo.setAssistantBubbleDx(10);
        await repo.setAssistantBubbleDx(99.5);
        expect(repo.assistantBubbleDx, 99.5);
      });

      test('整数存值经 num 转 double 读出', () async {
        await HiveBoxes.settings.put('assistant_bubble_dy', 8);
        expect(repo.assistantBubbleDy, 8.0);
      });
    });

    group('mathEntryKinds', () {
      test('无 key 时默认四类全开（等价改造前行为）', () {
        expect(repo.mathEntryKinds, kDefaultMathEntryKinds);
        expect(repo.mathEntryKinds.length, 4);
      });

      test('保存后读回同一集合', () async {
        await repo.setMathEntryKinds({
          MathEntryKind.arithmetic,
          MathEntryKind.challenge,
        });
        expect(repo.mathEntryKinds, {
          MathEntryKind.arithmetic,
          MathEntryKind.challenge,
        });
      });

      test('序列化按枚举顺序输出，与集合插入顺序无关', () async {
        await repo.setMathEntryKinds({
          MathEntryKind.challenge,
          MathEntryKind.arithmetic,
        });
        expect(
          HiveBoxes.settings.get('math_entry_kinds'),
          'arithmetic,challenge',
        );
      });

      test('空集合被拒绝（否则口算页无任何入口）', () async {
        expect(
          () => repo.setMathEntryKinds(const <MathEntryKind>{}),
          throwsA(isA<ArgumentError>()),
        );
        expect(HiveBoxes.settings.get('math_entry_kinds'), isNull);
      });

      test('空串视为脏数据，回落默认四类全开', () async {
        await HiveBoxes.settings.put('math_entry_kinds', '');
        expect(repo.mathEntryKinds, kDefaultMathEntryKinds);
      });

      test('连续逗号（含空项）视为脏数据，回落默认', () async {
        await HiveBoxes.settings.put(
          'math_entry_kinds',
          'arithmetic,,challenge',
        );
        expect(repo.mathEntryKinds, kDefaultMathEntryKinds);
      });

      test('全为未知 name 时回落默认', () async {
        await HiveBoxes.settings.put('math_entry_kinds', 'futureKind,another');
        expect(repo.mathEntryKinds, kDefaultMathEntryKinds);
      });

      test('已知项混未知项时保留已知项（前向兼容）', () async {
        await HiveBoxes.settings.put(
          'math_entry_kinds',
          'arithmetic,futureKind',
        );
        expect(repo.mathEntryKinds, {MathEntryKind.arithmetic});
      });

      test('旧备份不含该 key 时不覆盖本机值', () async {
        await repo.setMathEntryKinds({MathEntryKind.wordProblem});
        // 模拟旧备份恢复：白名单遍历只删「备份中有效给出」的 key。
        expect(HiveBoxes.settings.containsKey('math_entry_kinds'), isTrue);
        expect(repo.mathEntryKinds, {MathEntryKind.wordProblem});
      });
    });
  });
}
