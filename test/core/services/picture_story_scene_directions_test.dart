import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/prompts/generation_prompt_defaults.dart';
import 'package:poemath/core/services/picture_story_scene_directions.dart';
import 'package:poemath/data/models/picture_story_generation_draft.dart';

void main() {
  test('每个可选主题都能为最大批次提供十个明确且唯一的方向', () {
    final ids = PictureStorySceneDirections.all.map((item) => item.id).toList();
    expect(ids.toSet(), hasLength(ids.length));

    for (final theme in PictureStoryGenerationOptions.availableThemes) {
      final directions = PictureStorySceneDirections.forThemes([theme]);
      expect(directions, hasLength(10), reason: theme);
      for (final direction in directions) {
        expect(direction.theme, theme);
        expect(direction.setting.trim(), isNotEmpty);
        expect(direction.event.trim(), isNotEmpty);
        expect(direction.action.trim(), isNotEmpty);
        expect(direction.composition.trim(), isNotEmpty);
      }
    }
  });

  test('相邻五题批次使用不重叠的方向并可按游标确定性恢复', () {
    const themes = ['自然观察', '友爱互助'];
    final first = PictureStorySceneDirections.reserve(
      themes: themes,
      cursor: 0,
      count: 5,
    );
    final second = PictureStorySceneDirections.reserve(
      themes: themes,
      cursor: 5,
      count: 5,
    );
    final resumed = PictureStorySceneDirections.reserve(
      themes: themes,
      cursor: 0,
      count: 5,
    );

    expect(first.map((item) => item.id).toSet(), hasLength(5));
    expect(second.map((item) => item.id).toSet(), hasLength(5));
    expect(
      first
          .map((item) => item.id)
          .toSet()
          .intersection(second.map((item) => item.id).toSet()),
      isEmpty,
    );
    expect(resumed.map((item) => item.id), first.map((item) => item.id));
  });

  test('最长自定义偏好、场景或单题补充要求叠加方向后仍不超过生图上限', () {
    final directions = PictureStorySceneDirections.all;
    final multiScenePrompts = [
      for (final direction in directions)
        appendPictureStorySceneDirection(
          buildPictureStoryImagePrompt(
            '场' * kPictureStorySceneDescriptionMaxLength,
            promptOverride: '图' * kPictureStoryImagePromptMaxLength,
          ),
          direction.imageInstruction,
        ),
    ];
    const themes = '日常生活、校园活动、自然观察、动物朋友、家庭故事、友爱互助';
    final singleDescription = '主题：$themes\n难度：成长中\n补充要求：${'补' * 1000}';
    final singleScenePrompts = [
      for (final direction in directions)
        appendPictureStorySceneDirection(
          buildPictureStoryImagePrompt(
            singleDescription,
            promptOverride: '图' * kPictureStoryImagePromptMaxLength,
          ),
          direction.imageInstruction,
        ),
    ];

    expect(
      [
        ...multiScenePrompts,
        ...singleScenePrompts,
      ].map((prompt) => prompt.runes.length).reduce((a, b) => a > b ? a : b),
      lessThanOrEqualTo(4000),
    );
  });
}
