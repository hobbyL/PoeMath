/// Shared readiness check for picture-story answers before completion or AI
/// feedback. Punctuation and whitespace do not count as an answer.
enum PictureStoryAnswerReadiness { empty, short, ready, tooLong }

class PictureStoryAnswerValidation {
  const PictureStoryAnswerValidation._({
    required this.readiness,
    required this.meaningfulCharacterCount,
    required this.characterCount,
  });

  static const maxLength = 6000;
  static const shortAnswerCharacterCount = 3;

  final PictureStoryAnswerReadiness readiness;
  final int meaningfulCharacterCount;
  final int characterCount;

  bool get canSubmit =>
      readiness == PictureStoryAnswerReadiness.short ||
      readiness == PictureStoryAnswerReadiness.ready;

  bool get needsConfirmation => readiness == PictureStoryAnswerReadiness.short;

  static PictureStoryAnswerValidation inspect(String answer) {
    final characterCount = answer.runes.length;
    final meaningfulCharacterCount = answer.runes
        .where(_isLetterOrNumber)
        .length;
    final readiness = characterCount > maxLength
        ? PictureStoryAnswerReadiness.tooLong
        : meaningfulCharacterCount == 0
        ? PictureStoryAnswerReadiness.empty
        : meaningfulCharacterCount <= shortAnswerCharacterCount
        ? PictureStoryAnswerReadiness.short
        : PictureStoryAnswerReadiness.ready;
    return PictureStoryAnswerValidation._(
      readiness: readiness,
      meaningfulCharacterCount: meaningfulCharacterCount,
      characterCount: characterCount,
    );
  }

  static bool _isLetterOrNumber(int rune) {
    // Latin letters/digits and common full-width equivalents.
    if ((rune >= 0x30 && rune <= 0x39) ||
        (rune >= 0x41 && rune <= 0x5a) ||
        (rune >= 0x61 && rune <= 0x7a) ||
        (rune >= 0xff10 && rune <= 0xff19) ||
        (rune >= 0xff21 && rune <= 0xff3a) ||
        (rune >= 0xff41 && rune <= 0xff5a)) {
      return true;
    }

    // Han characters, including common extension planes, plus Japanese and
    // Korean writing systems used in multilingual answers.
    return (rune >= 0x3400 && rune <= 0x4dbf) ||
        (rune >= 0x4e00 && rune <= 0x9fff) ||
        (rune >= 0xf900 && rune <= 0xfaff) ||
        (rune >= 0x20000 && rune <= 0x323af) ||
        (rune >= 0x3041 && rune <= 0x3096) ||
        (rune >= 0x30a1 && rune <= 0x30fa) ||
        (rune >= 0xac00 && rune <= 0xd7a3);
  }
}
