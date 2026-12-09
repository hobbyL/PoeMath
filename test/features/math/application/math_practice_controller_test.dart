import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/math_adventure_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/math/application/math_practice_controller.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/features/math/practice_clock.dart';
import 'package:poemath/features/math/providers/math_practice_services.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../../helpers/hive_test_helper.dart';

class _Clock extends PracticeClock {
  int milliseconds = 0;
  bool stopped = true;
  @override
  int get elapsedMilliseconds => milliseconds;
  @override
  int get elapsedSeconds => milliseconds ~/ 1000;
  @override
  void start({int elapsedMilliseconds = 0}) {
    milliseconds = elapsedMilliseconds;
    stopped = false;
  }

  @override
  void finish() => stopped = true;
  void advance(int amount) {
    if (!stopped) milliseconds += amount;
  }
}

class _HeldSessions extends MathSessionRepository {
  _HeldSessions({required this.completed});
  final bool completed;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> save(MathSession session) async {
    if (session.isComplete == completed && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    await super.save(session);
  }
}

class _FailAttemptOnce extends UserStatsRepository {
  bool fail = true;
  @override
  Future<void> recordMathAttempt({
    required bool isCorrect,
    required int bestStreak,
    String? activityId,
  }) async {
    if (fail) {
      fail = false;
      throw StateError('模拟统计失败');
    }
    await super.recordMathAttempt(
      isCorrect: isCorrect,
      bestStreak: bestStreak,
      activityId: activityId,
    );
  }
}

class _FailRemoveOnce extends PracticeDraftRepository {
  bool fail = true;
  @override
  Future<void> remove(String kind, {String? sessionId, String? scope}) async {
    if (fail) {
      fail = false;
      throw StateError('模拟清除完成草稿失败');
    }
    await super.remove(kind, sessionId: sessionId, scope: scope);
  }
}

class _FailSaveOnce extends PracticeDraftRepository {
  bool fail = true;

  @override
  Future<void> save(String kind, Map<String, dynamic> data, {String? scope}) {
    if (fail) {
      fail = false;
      throw StateError('模拟草稿保存失败');
    }
    return super.save(kind, data, scope: scope);
  }
}

final _problem = MathProblem(
  operands: [NumberValue.fromInt(2), NumberValue.fromInt(3)],
  operators: const [Operator.add],
  result: NumberValue.fromInt(5),
  mode: ProblemMode.findResult,
  grade: 1,
  semester: '上',
  skillId: 'addition',
);
const _node = MathAdventureNode(grade: 1, semester: '上', skillId: 'addition');

Map<String, dynamic> _draft({
  int count = 1,
  String id = 'controller-session',
}) => {
  'sessionId': id,
  'startedAt': DateTime(2026, 12, 8, 10).toIso8601String(),
  'elapsedMilliseconds': 12000,
  'index': 0,
  'input': '',
  'request': MathPracticeRequest(
    grade: 1,
    semester: '上',
    count: count,
    difficulty: DifficultyLevel.medium,
  ).toJson(),
  'problems': List.generate(count, (_) => _problem.toJson()),
  'records': <dynamic>[],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final controllers = <MathPracticeController>[];
  final containers = <ProviderContainer>[];
  setUp(() async {
    ProfileScope.reset();
    await setUpHiveForTesting();
  });
  tearDown(() async {
    for (final controller in controllers) {
      controller.dispose();
    }
    controllers.clear();
    await PracticeDraftRepository.whileRestoring(() async {});
    for (final container in containers) {
      container.dispose();
    }
    containers.clear();
    await tearDownHiveForTesting();
    ProfileScope.reset();
  });

  MathPracticeController create({
    MathSessionRepository? sessions,
    UserStatsRepository? stats,
    PracticeDraftRepository? drafts,
    _Clock? clock,
    bool adventure = false,
  }) {
    final container = ProviderContainer(
      overrides: [
        if (sessions != null)
          mathSessionRepositoryProvider.overrideWithValue(sessions),
        if (stats != null) userStatsRepositoryProvider.overrideWithValue(stats),
      ],
    );
    containers.add(container);
    final controller = MathPracticeController(
      drafts: drafts ?? PracticeDraftRepository(),
      progressWriter: container.read(mathPracticeProgressWriterProvider),
      settlementService: container.read(mathPracticeSettlementServiceProvider),
      clock: clock ?? _Clock(),
      adventureNode: adventure ? _node : null,
      adventure: adventure ? MathAdventureRepository() : null,
    );
    controllers.add(controller);
    return controller;
  }

  test('连续输入不依赖界面重建，提交等待期间重复操作不能重复记录', () async {
    final sessions = _HeldSessions(completed: false);
    addTearDown(() {
      if (!sessions.release.isCompleted) sessions.release.complete();
    });
    final controller = create(sessions: sessions);
    await controller.restore(_draft(count: 2));
    controller.appendInput('1');
    controller.appendInput('2');
    expect(controller.state.input, '12');
    controller.backspace();
    expect(controller.state.input, '1');
    controller.setInput('5');
    final pending = controller.submit();
    await sessions.entered.future;
    expect(controller.state.busy, isTrue);
    expect(controller.state.answeredCount, 1);
    expect(await controller.submit(), isNull);
    expect(await controller.next(), isNull);
    controller.appendInput('9');
    expect(controller.state.input, '5');
    sessions.release.complete();
    expect((await pending)!.isCorrect, isTrue);
    expect(UserStatsRepository().get().mathTotalProblems, 1);
    expect(UserStatsRepository().get().mathTotalCorrect, 1);
    expect(controller.state.correctCount, 1);
    await controller.next();
    expect(controller.state.index, 1);
    expect(controller.state.input, '');
    expect(controller.state.judgement, isNull);
    expect(controller.state.records.single.userAnswer, '5');
    expect(() => controller.state.records.clear(), throwsUnsupportedError);
  });

  test('按题续存笔迹，检查点剔除笔迹，整组完成后写入对应历史题', () async {
    final controller = create();
    await controller.restore(_draft(count: 2));
    final first = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'first',
          points: const [MathScratchpadPoint(1, 2)],
        ),
      ],
    );
    controller.updateScratchpad(first);
    await controller.saveDraft();
    controller.setInput('5');
    await controller.submit();
    expect(HiveBoxes.mathSessions.values.single.isComplete, isFalse);
    expect(
      HiveBoxes.mathSessions.values.single.problemRecords.single.scratchpad,
      isNull,
    );

    await controller.next();
    expect(controller.state.index, 1);
    expect(controller.state.scratchpads[0]!.strokes.single.id, 'first');
    final second = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'second',
          points: const [MathScratchpadPoint(3, 4)],
        ),
      ],
    );
    controller.updateScratchpad(second);
    await controller.saveDraft();
    final storedDraft = controller.drafts.get('math')!;
    expect(storedDraft['scratchpads'], contains('0'));
    expect(storedDraft['scratchpads'], contains('1'));

    controller.setInput('5');
    await controller.submit();
    await controller.next();
    final completed = HiveBoxes.mathSessions.values.singleWhere(
      (session) => session.isComplete,
    );
    expect(completed.problemRecords[0].scratchpad!.strokes.single.id, 'first');
    expect(completed.problemRecords[1].scratchpad!.strokes.single.id, 'second');
  });

  test('画布保存失败保留内存数据并可通过重试写入本机草稿', () async {
    final drafts = _FailSaveOnce();
    final controller = create(drafts: drafts);
    await controller.restore(_draft(count: 2));
    final document = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'retry',
          points: const [MathScratchpadPoint(5, 6)],
        ),
      ],
    );
    controller.updateScratchpad(document);
    await expectLater(controller.saveDraft(), throwsStateError);
    expect(controller.state.draftSaveError, isNotNull);
    expect(controller.state.scratchpads[0]!.strokes.single.id, 'retry');
    await controller.saveDraft();
    expect(controller.state.draftSaveError, isNull);
    expect(drafts.get('math')!['scratchpads'], contains('0'));
  });

  test('统计失败保持当前题，下一步补写成功后才推进且错题只记一次', () async {
    final controller = create(stats: _FailAttemptOnce());
    await controller.restore(_draft(count: 2));
    controller.setInput('4');
    await expectLater(controller.submit(), throwsStateError);
    expect(controller.state.busy, isFalse);
    expect(controller.state.index, 0);
    expect(controller.state.judgement!.isCorrect, isFalse);
    expect((controller.drafts.get('math')!['records'] as List), hasLength(1));
    await controller.next();
    expect(controller.state.index, 1);
    expect(UserStatsRepository().get().mathTotalProblems, 1);
    expect(HiveBoxes.mathMistakes.values.single.wrongCount, 1);
    expect(HiveBoxes.mathMistakes.values.single.userAnswer, '4');
  });

  for (final completed in [false, true]) {
    test('离页后完成已登记的${completed ? '结算' : '检查点'}，恢复等待整条写入且不再通知页面', () async {
      final sessions = _HeldSessions(completed: completed);
      addTearDown(() {
        if (!sessions.release.isCompleted) sessions.release.complete();
      });
      final controller = create(sessions: sessions);
      await controller.restore(_draft());
      controller.setInput('5');
      var notifications = 0;
      controller.addListener(() => notifications++);
      final Future<Object?> pending;
      if (completed) {
        await controller.submit();
        pending = controller.next();
      } else {
        pending = controller.submit();
      }
      await sessions.entered.future;
      controller.dispose();
      controllers.remove(controller);
      final countAtDispose = notifications;
      // 恢复中的旧结果被屏障拒绝，但已进入的写入必须全部完成。
      final rejected = expectLater(pending, throwsStateError);
      var restored = false;
      final restoring = PracticeDraftRepository.whileRestoring(() async {
        expect(UserStatsRepository().get().mathTotalProblems, 1);
        expect(HiveBoxes.mathSessions.values.single.isComplete, completed);
        expect(HiveBoxes.learningActivities.length, completed ? 1 : 0);
        expect(HiveBoxes.checkIns.length, completed ? 1 : 0);
        expect(UserStatsRepository().get().totalStars, completed ? 3 : 0);
        restored = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(restored, isFalse);
      sessions.release.complete();
      await rejected;
      await restoring;
      expect(notifications, countAtDispose);
    });
  }

  test('清除草稿失败可同 ID 重试，完成时间、时长和奖励意图冻结', () async {
    final clock = _Clock();
    final controller = create(drafts: _FailRemoveOnce(), clock: clock);
    await controller.restore(_draft());
    controller.setInput('5');
    await controller.submit();
    clock.advance(4000);
    await expectLater(controller.next(), throwsStateError);
    final failed = controller.drafts.get('math')!;
    final finishedAt = controller.state.completedAt;
    expect(failed['elapsedMilliseconds'], 16000);
    expect(controller.state.busy, isFalse);
    clock.advance(60000);
    final result = (await controller.next())!;
    expect(result.session.id, 'controller-session');
    expect(result.session.finishedAt, finishedAt);
    expect(result.session.durationSeconds, 16);
    expect(controller.state.petRewardIntentJson, failed['petRewardIntentJson']);
    expect(controller.drafts.get('math'), isNull);
    expect(HiveBoxes.learningActivities.length, 1);
    expect(UserStatsRepository().get().totalStars, 3);
    expect(UserStatsRepository().get().mathTotalProblems, 1);
    expect(
      identical(await controller.next(), result),
      isTrue,
      reason: '页面后置反馈失败可重新取得同一结果',
    );
    controller.start(controller.state.request!);
    expect(controller.state.sessionId, isNot('controller-session'));
    expect(controller.state.request!.count, 1);
    expect(controller.state.records, isEmpty);
    expect(controller.state.completedAt, isNull);
    expect(controller.state.petRewardIntentJson, isNull);
  });

  test('损坏草稿不发布半解析状态，退出仍保留原草稿', () async {
    final draft = _draft()..['startedAt'] = 'invalid';
    final controller = create();
    await controller.drafts.save('math', draft);
    await expectLater(controller.restore(draft), throwsFormatException);
    expect(controller.state.ready, isFalse);
    expect(controller.state.problems, isEmpty);
    await controller.saveDraft();
    expect(controller.drafts.get('math')!['startedAt'], 'invalid');
    expect(HiveBoxes.mathSessions.values, isEmpty);
  });

  test('普通和探险控制器状态独立，探险换题不改变普通输入或草稿', () async {
    final ordinary = create();
    await ordinary.restore(_draft(count: 2));
    ordinary.setInput('12');
    await ordinary.saveDraft();
    final adventure = create(adventure: true);
    adventure.start(
      const MathPracticeRequest(
        grade: 1,
        semester: '上',
        count: 2,
        difficulty: DifficultyLevel.medium,
        skillId: 'addition',
        adventureProfileId: 'default',
      ),
    );
    final expected = ordinary.state;
    adventure.setInput(adventure.state.currentProblem!.answerText);
    await adventure.submit();
    await adventure.next();
    expect(adventure.state.index, 1);
    expect(identical(ordinary.state, expected), isTrue);
    expect(ordinary.drafts.get('math')!['input'], '12');
    expect(ordinary.drafts.get('math')!['index'], 0);
    expect(
      adventure.drafts.get(
        MathAdventureNode.draftKind,
        scope: _node.scope,
      )!['index'],
      1,
    );
  });

  test('恢复 epoch 或档案变化后旧控制器不能重新生成或提交', () async {
    final old = create();
    await old.restore(_draft());
    old.setInput('5');
    await PracticeDraftRepository.whileRestoring(
      PracticeDraftRepository.clearAll,
    );
    await expectLater(old.submit(), throwsStateError);
    expect(() => old.start(old.state.request!), throwsStateError);
    expect(HiveBoxes.mathSessions.values, isEmpty);
    final current = create();
    await current.restore(_draft(id: 'new-profile'));
    current.setInput('5');
    ProfileScope.switchTo('another');
    ProfileScope.switchTo('default');
    expect(current.state.ready, isFalse);
    expect(await current.submit(), isNull);
    expect(() => current.start(current.state.request!), throwsStateError);
    expect(HiveBoxes.mathSessions.values, isEmpty);
  });
}
