import 'package:flutter/material.dart';
import 'package:poemath/features/english/phonics/phonics_lesson_page.dart';

/// Compatibility for local links to the previously accepted sample.
class EnglishPhonicsSamplePage extends StatelessWidget {
  const EnglishPhonicsSamplePage({super.key});
  @override
  Widget build(BuildContext context) =>
      const EnglishPhonicsLessonPage(lessonId: 'u01-l01');
}
