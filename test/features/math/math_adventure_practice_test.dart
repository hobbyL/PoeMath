import 'package:poemath/core/widgets/page_animation_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/sound_service.dart';
import 'package:poemath/app.dart';
import 'package:poemath/core/routing/app_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/features/home/practice_resume_section.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/math_adventure_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/math/adventure/math_adventure_practice_page.dart';
import 'package:poemath/features/math/adventure/math_adventure_providers.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/features/math/math_practice_page.dart';
import 'package:poemath/features/math/widgets/math_practice_view.dart';
import 'package:poemath/features/math/widgets/infinite_scratch_canvas.dart';
import 'package:poemath/features/math/widgets/math_scratchpad_floating_panel.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/features/math/widgets/session_result_dialog.dart';
import 'package:poemath/features/math/widgets/number_keypad.dart';
import 'package:poemath/features/math/adventure/math_adventure_page.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/math_practice_test_helper.dart';
import '../../helpers/day_key_override.dart';

class _SilentSound extends SoundService {
  _SilentSound() : super(SettingsRepository());
  @override
  Future<void> playCompletion() async {}
}

class _FailProgressOnce extends MathAdventureRepository {
  bool fail = true;
  @override
  Future<MathAdventureCompletion> complete({
    required MathAdventureNode node,
    required DifficultyLevel difficulty,
    required int totalProblems,
    required int correctCount,
    required void Function() ensureCurrent,
  }) async {
    if (fail) {
      fail = false;
      throw StateError('模拟探险进度写失败');
    }
    return super.complete(
      node: node,
      difficulty: difficulty,
      totalProblems: totalProblems,
      correctCount: correctCount,
      ensureCurrent: ensureCurrent,
    );
  }
}

class _FailRemoveOnce extends PracticeDraftRepository {
  bool fail = true;
  @override
  Future<void> remove(String kind, {String? sessionId, String? scope}) async {
    if (kind == MathAdventureNode.draftKind && fail) {
      fail = false;
      throw StateError('模拟草稿删除失败');
    }
    return super.remove(kind, sessionId: sessionId, scope: scope);
  }
}

const _node = MathAdventureNode(grade: 1, semester: '上', skillId: 'addition');
final _problem = MathProblem(
  operands: [NumberValue.fromInt(2), NumberValue.fromInt(3)],
  operators: const [Operator.add],
  result: NumberValue.fromInt(5),
  mode: ProblemMode.findResult,
  grade: 1,
  semester: '上',
  skillId: 'addition',
);

Map<String, dynamic> _draft({bool finished = true, bool correct = false}) => {
  'sessionId': 'adventure-checkpoint',
  'startedAt': DateTime(2026, 11, 20, 10).toIso8601String(),
  if (finished) 'completedAt': DateTime(2026, 11, 20, 10, 1).toIso8601String(),
  'elapsedMilliseconds': 60000,
  'index': 0,
  'input': '4',
  'request': const MathPracticeRequest(
    grade: 1,
    semester: '上',
    count: 1,
    difficulty: DifficultyLevel.medium,
    skillId: 'addition',
    adventureProfileId: 'default',
  ).toJson(),
  'problems': [_problem.toJson()],
  'records': [
    if (finished)
      ProblemRecord(
        problemText: _problem.problemText,
        answerText: '5',
        userAnswer: correct ? '5' : '4',
        isCorrect: correct,
        problem: _problem.toJson(),
      ).toJson(),
  ],
};

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForWidgetTesting);

  Future<void> saveDraft(Map<String, dynamic> draft) async {
    final drafts = PracticeDraftRepository();
    drafts.claim(MathAdventureNode.draftKind, scope: _node.scope);
    await drafts.save(MathAdventureNode.draftKind, draft, scope: _node.scope);
    await drafts.save('math', {
      'sessionId': 'ordinary',
      'problems': <dynamic>[],
      'records': <dynamic>[],
    });
  }

  Future<void> mount(
    WidgetTester tester, {
    MathAdventureRepository? repository,
    PracticeDraftRepository? drafts,
    MathAdventureNode node = _node,
    bool resume = true,
  }) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            soundServiceProvider.overrideWithValue(_SilentSound()),
            if (repository != null)
              mathAdventureRepositoryProvider.overrideWithValue(repository),
            if (drafts != null)
              mathAdventureDraftRepositoryProvider.overrideWithValue(
                () => drafts,
              ),
          ],
          child: MaterialApp(
            builder: appFeedbackTestBuilder,
            home: MathAdventurePracticePage(node: node, resume: resume),
          ),
        ),
      );
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  for (final failure in ['none', 'progress', 'draft']) {
    testWidgets('探险整组 $failure：全对推进、失败重开幂等且普通草稿保留', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await drainHiveWritesForTesting(tester);
      });
      await tester.runAsync(() => saveDraft(_draft(correct: true)));
      await mount(
        tester,
        repository: failure == 'progress' ? _FailProgressOnce() : null,
        drafts: failure == 'draft' ? _FailRemoveOnce() : null,
      );
      final stars = HiveBoxes.userStats.values.first.totalStars;
      if (failure != 'none') {
        expect(find.byType(SessionResultDialog), findsNothing);
        expect(
          PracticeDraftRepository().get(
            MathAdventureNode.draftKind,
            scope: _node.scope,
          ),
          isNotNull,
        );
        await tester.runAsync(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await mount(tester);
        expect(HiveBoxes.userStats.values.first.totalStars, stars);
      }
      expect(MathAdventureRepository().read(1, '上').completedSkillIds, {
        'addition',
      });
      expect(find.byType(SessionResultDialog), findsOneWidget);
      expect(find.text('回到探险地图'), findsOneWidget);
      expect(PracticeDraftRepository().get('math')!['sessionId'], 'ordinary');
      expect(
        PracticeDraftRepository().get(
          MathAdventureNode.draftKind,
          scope: _node.scope,
        ),
        isNull,
      );
      expect(HiveBoxes.mathSessions.length, 1);
    });
  }

  for (final failRemove in [false, true]) {
    testWidgets('错题完成态续练不解锁，清理重试=$failRemove，学习记录仍保留', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await drainHiveWritesForTesting(tester);
      });
      await tester.runAsync(() => saveDraft(_draft()));
      await mount(tester, drafts: failRemove ? _FailRemoveOnce() : null);
      if (failRemove) {
        expect(find.byType(SessionResultDialog), findsNothing);
        await tester.runAsync(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await mount(tester);
      }
      final progress = MathAdventureRepository().read(1, '上');
      expect(progress.completedSkillIds, isEmpty);
      expect(progress.collectedRegionIds, isEmpty);
      expect(find.text('这一站还没通过'), findsOneWidget);
      expect(find.text('再闯这一站'), findsOneWidget);
      expect(find.text('这一站，全对通过！'), findsNothing);
      expect(HiveBoxes.mathSessions.length, 1);
      expect(HiveBoxes.mathSessions.values.single.correctCount, 0);
      expect(PracticeDraftRepository().get('math')!['sessionId'], 'ordinary');
      expect(
        PracticeDraftRepository().get(
          MathAdventureNode.draftKind,
          scope: _node.scope,
        ),
        isNull,
      );
    });
  }

  testWidgets('未完成续练不推进且局部题目不覆盖外部普通题组', (tester) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
    await tester.runAsync(() => saveDraft(_draft(finished: false)));
    await mount(tester);
    expect(MathAdventureRepository().read(1, '上').completedSkillIds, isEmpty);
    expect(find.byType(SessionResultDialog), findsNothing);
    expect(
      mathPracticeStateOf(tester).request!.adventureNode!.scope,
      _node.scope,
    );
    expect(mathPracticeStateOf(tester).problems, hasLength(1));
    expect(PracticeDraftRepository().get('math')!['sessionId'], 'ordinary');
  });

  testWidgets('普通页面仍在路由栈中时探险答题不改变原输入和题组', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      await drainHiveWritesForTesting(tester);
    });
    await tester.runAsync(() async {
      await saveDraft(_draft(finished: false));
      await SettingsRepository().setSoundEnabled(false);
      await SettingsRepository().setHapticEnabled(false);
      await PracticeDraftRepository().save('math', {
        ..._draft(finished: false),
        'sessionId': 'ordinary-live',
        'input': '12',
        'request': const MathPracticeRequest(
          grade: 1,
          semester: '上',
          count: 1,
          difficulty: DifficultyLevel.medium,
        ).toJson(),
      });
    });
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          navigatorKey: navigator,
          builder: (_, child) =>
              PageAnimationScope(enabled: false, child: child!),
          home: const MathPracticePage(resume: true),
        ),
      ),
    );
    await tester.pump();
    final ordinary = mathPracticeStateOf(tester);
    expect(ordinary.input, '12');
    // 保留普通页面；顶部探险由同一 ProviderScope 的工厂创建独立控制器。
    navigator.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            const MathAdventurePracticePage(node: _node, resume: true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(
      mathPracticeStateOf(tester).request!.adventureNode!.scope,
      _node.scope,
    );
    await tester.runAsync(() => tester.tap(find.byIcon(Icons.check_rounded)));
    await drainHiveWritesForTesting(tester);
    await tester.pump();
    expect(mathPracticeStateOf(tester).records.single.userAnswer, '4');
    final allStates = tester
        .widgetList<MathPracticeView>(
          find.byType(MathPracticeView, skipOffstage: false),
        )
        .map((view) => view.state)
        .toList();
    expect(allStates, hasLength(2));
    final stillOrdinary = allStates.singleWhere(
      (state) => state.sessionId == 'ordinary-live',
    );
    expect(identical(stillOrdinary, ordinary), isTrue);
    expect(stillOrdinary.input, '12');
    expect(stillOrdinary.records, isEmpty);
    expect(PracticeDraftRepository().get('math')!['input'], '12');
    await tester.pump(const Duration(seconds: 1));
  });

  test('草稿工厂实例独立，旧页面不能覆盖或删除同节点的新草稿', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final factory = container.read(mathAdventureDraftRepositoryProvider);
    final first = factory();
    final second = factory();
    expect(identical(first, second), isFalse);
    first.claim(MathAdventureNode.draftKind, scope: _node.scope);
    await first.save(MathAdventureNode.draftKind, _draft(), scope: _node.scope);
    second.claim(MathAdventureNode.draftKind, scope: _node.scope);
    await second.save(MathAdventureNode.draftKind, {
      ..._draft(),
      'sessionId': 'new-page',
    }, scope: _node.scope);
    await expectLater(
      first.save(MathAdventureNode.draftKind, _draft(), scope: _node.scope),
      throwsStateError,
    );
    await expectLater(
      first.remove(MathAdventureNode.draftKind, scope: _node.scope),
      throwsStateError,
    );
    expect(
      second.get(MathAdventureNode.draftKind, scope: _node.scope)!['sessionId'],
      'new-page',
    );
  });

  testWidgets('新开使用持久难度与题量，不消耗普通入口的临时题量与专项', (tester) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
    await tester.runAsync(() async {
      await SettingsRepository().setMathBatchSize(3);
      await SettingsRepository().setMathDifficulty('hard');
      await SettingsRepository().setMathPracticeMode('vertical');
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    const ordinary = MathPracticeRequest(
      grade: 1,
      semester: '上',
      count: 7,
      difficulty: DifficultyLevel.hard,
      mode: ProblemMode.vertical,
    );
    container.read(nextMathPracticeRequestProvider.notifier).setNext(ordinary);
    container.read(mathBatchSizeOverrideProvider.notifier).setNext(7);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          builder: appFeedbackTestBuilder,
          home: MathAdventurePracticePage(node: _node),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await drainHiveWritesForTesting(tester);
    final draft = PracticeDraftRepository().get(
      MathAdventureNode.draftKind,
      scope: _node.scope,
    )!;
    final request = MathPracticeRequest.fromJson(
      draft['request'] as Map<String, dynamic>,
    );
    expect(request.count, 3);
    expect(request.difficulty, DifficultyLevel.hard);
    expect(request.mode, isNull);
    final generatedProblems = (draft['problems'] as List<dynamic>)
        .map((problem) => MathProblem.fromJson(problem as Map<String, dynamic>))
        .toList();
    expect(generatedProblems, hasLength(3));
    expect(
      generatedProblems.every(
        (problem) =>
            problem.skillId == _node.skillId &&
            problem.grade == _node.grade &&
            problem.semester == _node.semester,
      ),
      isTrue,
    );
    expect(
      container.read(nextMathPracticeRequestProvider.notifier).peek(),
      same(ordinary),
    );
    expect(container.read(mathBatchSizeOverrideProvider), 7);
  });

  testWidgets('地图新练习沿用持久简单难度', (tester) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
    await tester.runAsync(() async {
      await SettingsRepository().setMathBatchSize(2);
      await SettingsRepository().setMathDifficulty('easy');
    });

    await mount(tester, node: _node, resume: false);
    final state = mathPracticeStateOf(tester);
    expect(state.request!.difficulty, DifficultyLevel.easy);
    expect(state.request!.count, 2);
    expect(state.problems, hasLength(2));
    expect(
      state.problems.every(
        (problem) =>
            problem.skillId == _node.skillId &&
            problem.grade == _node.grade &&
            problem.semester == _node.semester,
      ),
      isTrue,
    );
  });

  testWidgets('地图练习草稿画布保存到节点并在续练时恢复', (tester) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
    await tester.runAsync(() async {
      await SettingsRepository().setMathBatchSize(2);
      await SettingsRepository().setMathDifficulty('hard');
      await SettingsRepository().setSoundEnabled(false);
      await SettingsRepository().setHapticEnabled(false);
      await PracticeDraftRepository().save('math', {
        'sessionId': 'ordinary-draft',
        'problems': <dynamic>[],
        'records': <dynamic>[],
      });
    });

    await mount(tester, node: _node, resume: false);
    expect(find.byKey(const ValueKey('math-scratchpad-open')), findsOneWidget);
    expect(
      mathPracticeStateOf(tester).request!.difficulty,
      DifficultyLevel.hard,
    );
    await tester.tap(find.byKey(const ValueKey('math-scratchpad-open')));
    await tester.pump();

    final canvas = find.byType(InfiniteScratchCanvas);
    expect(find.byType(MathScratchpadFloatingPanel), findsOneWidget);
    final stroke = await tester.startGesture(tester.getCenter(canvas));
    await stroke.moveBy(const Offset(20, 20));
    await stroke.up();
    await tester.pump();
    expect(
      tester.widget<InfiniteScratchCanvas>(canvas).document.strokes,
      hasLength(1),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await drainHiveWritesForTesting(tester);

    final stored = PracticeDraftRepository().get(
      MathAdventureNode.draftKind,
      scope: _node.scope,
    )!;
    final savedScratchpads = stored['scratchpads'] as Map<String, dynamic>;
    final savedDocument = MathScratchpadDocument.fromJson(
      savedScratchpads['0'],
    );
    expect(savedDocument.strokes, hasLength(1));
    expect(
      PracticeDraftRepository().get('math')!['sessionId'],
      'ordinary-draft',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
    await mount(tester, node: _node, resume: true);
    expect(
      mathPracticeStateOf(tester).request!.difficulty,
      DifficultyLevel.hard,
    );
    await tester.tap(find.byKey(const ValueKey('math-scratchpad-open')));
    await tester.pump();
    final restoredCanvas = tester.widget<InfiniteScratchCanvas>(
      find.byType(InfiniteScratchCanvas),
    );
    expect(restoredCanvas.document.strokes, hasLength(1));
    expect(restoredCanvas.document.strokes.single.points, isNotEmpty);
    expect(
      PracticeDraftRepository().get('math')!['sessionId'],
      'ordinary-draft',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('续练保留原组难度题量；切档再切回令旧页失效', (tester) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
      ProfileScope.reset();
    });
    await tester.runAsync(() async {
      await saveDraft(_draft(finished: false));
      await SettingsRepository().setLearningBackground(6, '下');
      await SettingsRepository().setMathDifficulty('easy');
      await SettingsRepository().setMathBatchSize(100);
    });
    await mount(tester);
    expect(find.text('1 / 1'), findsOneWidget);
    expect(
      mathPracticeStateOf(tester).request!.difficulty,
      DifficultyLevel.medium,
    );
    expect(mathPracticeStateOf(tester).request!.count, 1);
    expect(mathPracticeStateOf(tester).problems, hasLength(1));
    expect(find.textContaining('无法恢复'), findsNothing);
    ProfileScope.switchTo('child2');
    ProfileScope.reset();
    await tester.pump();
    expect(find.text('学习档案已切换，请返回地图重新进入'), findsOneWidget);
    expect(find.text('回到探险地图'), findsOneWidget);
    expect(MathAdventureRepository().read(1, '上').completedSkillIds, isEmpty);
  });

  test('首页同时枚举普通和两个探险草稿，损坏草稿可识别并单独放弃', () async {
    await saveDraft(_draft(finished: false));
    const second = MathAdventureNode(
      grade: 1,
      semester: '上',
      skillId: 'subtraction',
    );
    final drafts = PracticeDraftRepository();
    drafts.claim(MathAdventureNode.draftKind, scope: second.scope);
    await drafts.save(MathAdventureNode.draftKind, {
      'bad': true,
    }, scope: second.scope);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final list = await container.read(practiceDraftsProvider.future);
    expect(list.length, 3);
    final adventure = list.singleWhere((d) => d['scope'] == _node.scope);
    expect(adventure['label'], contains('1 年级上册'));
    expect(adventure['route'], contains('resume=1'));
    expect(
      list.singleWhere((d) => d['scope'] == second.scope)['invalid'],
      isTrue,
    );
    await PracticeDraftRepository().remove(
      MathAdventureNode.draftKind,
      scope: second.scope,
    );
    expect(
      drafts.get(MathAdventureNode.draftKind, scope: _node.scope),
      isNotNull,
    );
    expect(drafts.get('math'), isNotNull);
  });

  testWidgets('真实路由两站全对走通、返回保留地图位置、纪念册可达且可重玩', (tester) async {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await SettingsRepository().setMathBatchSize(1);
      await SettingsRepository().setSoundEnabled(false);
      await SettingsRepository().setHapticEnabled(false);
      await SettingsRepository().setPageAnimationsEnabled(false);
    });
    final container = ProviderContainer(overrides: [staticDayKeyOverride()]);
    addTearDown(container.dispose);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
    final router = container.read(appRouterProvider);
    router.go(AppRoutes.mathAdventure);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const App()),
      );
      await tester.pump();
    });
    await tester.pump(const Duration(seconds: 1));

    for (final label in ['整数加法', '整数减法']) {
      await tester.ensureVisible(find.text(label));
      await tester.pump();
      final scroll = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      final position = scroll.pixels;
      await tester.runAsync(() => tester.tap(find.text(label)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      for (
        var attempt = 0;
        attempt < 30 && find.text('1 / 1').evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(
        find.text('1 / 1'),
        findsOneWidget,
        reason:
            '$label: ${router.routeInformationProvider.value.uri}, ${find.byType(Text).evaluate().map((e) => (e.widget as Text).data)}',
      );
      final answer = mathPracticeStateOf(tester).currentProblem!.answerText;
      for (final digit in answer.split('')) {
        await tester.tap(
          find.descendant(
            of: find.byType(NumberKeypad),
            matching: find.text(digit),
          ),
        );
        await tester.pump();
      }
      await tester.runAsync(
        () => tester.tap(
          find.descendant(
            of: find.byType(NumberKeypad),
            matching: find.byIcon(Icons.check_rounded),
          ),
        ),
      );
      for (var attempt = 0; attempt < 40; attempt++) {
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        final button = tester.widget<FilledButton>(
          find.byKey(const ValueKey('math-next-problem-button')),
        );
        if (button.onPressed != null) break;
      }
      await tester.runAsync(() => tester.tap(find.text('查看成绩')));
      for (
        var attempt = 0;
        attempt < 80 && find.byType(SessionResultDialog).evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(SessionResultDialog), findsOneWidget);
      expect(find.textContaining('未达到口算打卡要求'), findsNothing);
      await tester.runAsync(() => tester.tap(find.text('回到探险地图')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      expect(find.byType(MathAdventurePage), findsOneWidget);
      expect(scroll.pixels, closeTo(position, 1));
    }
    expect(MathAdventureRepository().read(1, '上').collectedRegionIds, {
      'arithmetic_forest',
    });
    expect(find.text('本册探索完成！'), findsOneWidget);
    await tester.tap(find.byTooltip('打开纪念册'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('晨光叶 · 已收集'), findsOneWidget);
    router.pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.ensureVisible(find.text('整数加法'));
    await tester.runAsync(() => tester.tap(find.text('整数加法')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1 / 1'), findsOneWidget);
    expect(HiveBoxes.mathSessions.length, 2);
    expect(
      HiveBoxes.mathSessions.values.every(
        (session) =>
            session.problemType == MathSession.mathAdventureProblemType,
      ),
      isTrue,
    );
    expect(container.read(todayMathPracticeGroupsProvider), 0);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => tester.tap(find.byType(BackButton)));
    for (
      var attempt = 0;
      attempt < 30 &&
          find.byType(MathAdventurePracticePage).evaluate().isNotEmpty;
      attempt++
    ) {
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MathAdventurePage), findsOneWidget);
    expect(
      PracticeDraftRepository().get(
        MathAdventureNode.draftKind,
        scope: _node.scope,
      ),
      isNotNull,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    await drainHiveWritesForTesting(tester);
  });
}
