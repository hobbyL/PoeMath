import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/picture_story_answer_validation.dart';

void main() {
  test('空白、标点和符号没有有效文字', () {
    for (final answer in ['', ' \n\t', '！？……', '🙂🌟']) {
      expect(
        PictureStoryAnswerValidation.inspect(answer).readiness,
        PictureStoryAnswerReadiness.empty,
      );
    }
  });

  test('一到三个有效字符提示确认，较长表达可提交', () {
    final short = PictureStoryAnswerValidation.inspect('小猫。');
    expect(short.readiness, PictureStoryAnswerReadiness.short);
    expect(short.meaningfulCharacterCount, 2);
    expect(short.canSubmit, isTrue);
    expect(short.needsConfirmation, isTrue);

    final ready = PictureStoryAnswerValidation.inspect('小猫坐在窗前。');
    expect(ready.readiness, PictureStoryAnswerReadiness.ready);
    expect(ready.needsConfirmation, isFalse);
  });

  test('6000 字上限按完整答案计算', () {
    expect(PictureStoryAnswerValidation.inspect('猫' * 6000).canSubmit, isTrue);
    expect(
      PictureStoryAnswerValidation.inspect('猫' * 6001).readiness,
      PictureStoryAnswerReadiness.tooLong,
    );
  });
}
