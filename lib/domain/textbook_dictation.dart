import 'dart:math';

import 'package:poemath/data/models/textbook_course.dart';
import 'package:poemath/domain/textbook_recognition_content.dart';

/// 听写只取本课会写字；课内词句用于报题，不增加听写目标。
class TextbookDictationTarget {
  const TextbookDictationTarget({
    required this.id,
    required this.text,
    required this.pinyin,
    required this.prompt,
    required this.hasContext,
  });

  final String id, text, pinyin, prompt;
  final bool hasContext;
}

List<TextbookDictationTarget> textbookDictationTargets(
  TextbookCourseLesson lesson,
) => [
  for (final node in lesson.writingCharacters)
    () {
      final pinyin = recognitionCardPinyin(lesson, node);
      final pronunciation = recognitionPronunciation(pinyin);
      String? cue;
      if (pronunciation != null) {
        // 优先读课文原句；课文没有合适语境时再使用课内词语。
        for (final context in [...lesson.paragraphs, ...lesson.words]) {
          cue = _contextPrompt(context, node.text, pronunciation);
          if (cue != null) break;
        }
      }
      return TextbookDictationTarget(
        id: node.id,
        text: node.text,
        pinyin: pinyin,
        // 提示总是明确说出目标字；缺少有注音的课内语境时不虚构语境。
        prompt: cue ?? '请写：${node.text}。',
        hasContext: cue != null,
      );
    }(),
];

/// 非空白码点与注音对齐，标点占 token。只在目标字的读音相符时采用
/// 语境，并同时报出目标字与所在原句，避免只听到“请写第几个字”。
String? _contextPrompt(
  TextbookCourseParagraph node,
  String target,
  String pronunciation,
) {
  final pinyin = node.pinyin;
  if (pinyin == null) return null;
  final characters = <String>[];
  final tokens = <String>[];
  String? prompt() {
    if (characters.length < 2 || characters.length > 40) return null;
    for (var i = 0; i < characters.length; i++) {
      if (characters[i] == target &&
          recognitionPronunciation(tokens[i]) == pronunciation) {
        return '请写：$target，${characters.join()}的$target。';
      }
    }
    return null;
  }

  var token = 0;
  for (final rune in node.text.runes) {
    final character = String.fromCharCode(rune);
    if (character.trim().isEmpty) continue;
    if (recognitionIsHan(rune)) {
      characters.add(character);
      tokens.add(token < pinyin.length ? pinyin[token] : '');
    } else {
      final found = prompt();
      if (found != null) return found;
      characters.clear();
      tokens.clear();
    }
    token++;
  }
  return prompt();
}

/// 每轮打乱一次，保持原始清单与上一轮题序不受修改。
List<TextbookDictationTarget> shuffledDictationTargets(
  Iterable<TextbookDictationTarget> targets, {
  Random? random,
}) => List<TextbookDictationTarget>.of(targets)..shuffle(random);
