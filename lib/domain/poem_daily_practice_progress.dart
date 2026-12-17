import 'package:poemath/core/utils/calendar_dates.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/poem_identity.dart';
import 'package:poemath/domain/daily_practice_spacing.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/poem_practice_details.dart';

/// One poem's four required saved practice modes on a local calendar day.
class PoemDailyModeProgress {
  const PoemDailyModeProgress({
    required this.poemId,
    required this.progressiveRecitationComplete,
    required this.choiceQuizComplete,
    required this.fullDictationComplete,
    required this.readAlongComplete,
    required this.countedToday,
    required this.lastActivityAt,
  });

  final String poemId;
  final bool progressiveRecitationComplete;
  final bool choiceQuizComplete;
  final bool fullDictationComplete;
  final bool readAlongComplete;
  final bool countedToday;
  final DateTime lastActivityAt;

  bool get allModesComplete =>
      progressiveRecitationComplete &&
      choiceQuizComplete &&
      fullDictationComplete &&
      readAlongComplete;

  int get completedModeCount => [
    progressiveRecitationComplete,
    choiceQuizComplete,
    fullDictationComplete,
    readAlongComplete,
  ].where((complete) => complete).length;
}

/// Shared poem progress and spacing result for one target day.
class PoemDailyPracticeSummary {
  const PoemDailyPracticeSummary({required this.spacing, required this.today});

  final DailyPracticeSpacing spacing;

  /// Poems with a poem-practice activity saved today, newest activity first.
  final List<PoemDailyModeProgress> today;
}

/// Resolves the poem represented by the current daily practice session.
///
/// An explicitly selected poem takes precedence. Before a selection is saved,
/// keep the poem with the earliest activity as the active one so that starting
/// a second poem cannot silently replace existing progress.
PoemDailyModeProgress? activePoemDailyModeProgress(
  Iterable<PoemDailyModeProgress> progress, {
  String? selectedPoemId,
}) {
  final items = progress.toList(growable: false);
  if (selectedPoemId != null) {
    return items.where((poem) => poem.poemId == selectedPoemId).firstOrNull;
  }
  if (items.isEmpty) return null;
  return items.reduce(
    (oldest, poem) =>
        poem.lastActivityAt.isBefore(oldest.lastActivityAt) ? poem : oldest,
  );
}

typedef _PoemDayKey = ({String poemId, DateTime day});

/// Builds four-mode cycles from saved activity evidence and applies the shared
/// five-calendar-day spacing rule only to fully completed cycles.
PoemDailyPracticeSummary poemDailyPracticeSummary({
  required Iterable<LearningActivity> activities,
  required DateTime day,
}) {
  final dayBounds = localDayBounds(day);
  final byPoemDay = <_PoemDayKey, _MutablePoemModes>{};

  for (final activity in activities) {
    final type = activity.typeOrNull;
    if (activity.poemId == null ||
        activity.poemId!.isEmpty ||
        !activity.completedAt.isBefore(dayBounds.end) ||
        !const {
          LearningActivityType.poemRecitation,
          LearningActivityType.poemQuiz,
          LearningActivityType.poemDictation,
          LearningActivityType.readAlong,
        }.contains(type)) {
      continue;
    }

    final poemId = PoemIdentity.canonical(activity.poemId!);
    final completedDay = localDayBounds(activity.completedAt).start;
    final key = (poemId: poemId, day: completedDay);
    final modes = byPoemDay.putIfAbsent(
      key,
      () => _MutablePoemModes(activity.completedAt),
    );
    modes.observe(activity.completedAt);

    if (type == LearningActivityType.readAlong) {
      modes.readAlong = true;
      continue;
    }

    final details = _decodeDetails(activity.detailsJson);
    if (details == null) continue;
    switch (type) {
      case LearningActivityType.poemRecitation:
        if (details.mode == 'recite' && !details.targeted) {
          modes.progressiveRecitation = true;
        }
      case LearningActivityType.poemQuiz:
        if (details.mode == 'quiz' &&
            details.quizType == PoemPracticeDetails.choiceQuizType &&
            !details.targeted) {
          modes.choiceQuiz = true;
        }
      case LearningActivityType.poemDictation:
        if (details.mode == 'dictation' && !details.targeted) {
          modes.fullDictation = true;
        }
      default:
        break;
    }
  }

  final completeCycles = [
    for (final entry in byPoemDay.entries)
      if (entry.value.allModesComplete)
        (contentId: entry.key.poemId, completedAt: entry.key.day),
  ];
  final spacing = evaluateDailyPracticeSpacing(completeCycles, day: day);
  final today = [
    for (final entry in byPoemDay.entries)
      if (entry.key.day == dayBounds.start)
        entry.value.toProgress(
          poemId: entry.key.poemId,
          countedToday:
              entry.value.allModesComplete &&
              !spacing.hiddenContentIds.contains(entry.key.poemId),
        ),
  ]..sort((a, b) => b.lastActivityAt.compareTo(a.lastActivityAt));

  return PoemDailyPracticeSummary(
    spacing: spacing,
    today: List.unmodifiable(today),
  );
}

PoemPracticeDetails? _decodeDetails(String? json) {
  try {
    return PoemPracticeDetails.decode(json);
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}

class _MutablePoemModes {
  _MutablePoemModes(this.lastActivityAt);

  bool progressiveRecitation = false;
  bool choiceQuiz = false;
  bool fullDictation = false;
  bool readAlong = false;
  DateTime lastActivityAt;

  bool get allModesComplete =>
      progressiveRecitation && choiceQuiz && fullDictation && readAlong;

  void observe(DateTime completedAt) {
    if (completedAt.isAfter(lastActivityAt)) lastActivityAt = completedAt;
  }

  PoemDailyModeProgress toProgress({
    required String poemId,
    required bool countedToday,
  }) => PoemDailyModeProgress(
    poemId: poemId,
    progressiveRecitationComplete: progressiveRecitation,
    choiceQuizComplete: choiceQuiz,
    fullDictationComplete: fullDictation,
    readAlongComplete: readAlong,
    countedToday: countedToday,
    lastActivityAt: lastActivityAt,
  );
}
