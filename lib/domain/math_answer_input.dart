class MathAnswerInput {
  const MathAnswerInput._();

  static bool canAppend(String current, String key) {
    switch (key) {
      case '-':
        return current.isEmpty;
      case '/':
        return !current.contains('/');
      case '.':
        return !current.contains('.') && !current.contains('/');
      case '…':
        return !current.contains('…');
      default:
        return true;
    }
  }
}
