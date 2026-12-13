// test/features/math/word_problem/word_problem_preview_page_test.dart
//
// 预览页 widget 测试：勾选/取消与入库数量一致、丢弃题不入库且显示原因。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/services/llm/llm_models.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/data/repositories/llm_problem_repository.dart';
import 'package:poemath/features/math/word_problem/word_problem_preview_page.dart';
import 'package:poemath/features/math/word_problem/word_problem_providers.dart';
import 'package:poemath/features/math/word_problem/word_problem_generation_service.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../../helpers/hive_test_helper.dart';
import '../../../helpers/parent_access_test_helper.dart';
import '../../../helpers/app_feedback_test_host.dart';

/// addAll 恒抛异常的假仓储（模拟磁盘满/Box 损坏），W2 防护测试注入。
class _FailingLlmProblemRepository extends LlmProblemRepository {
  @override
  Future<void> addAll(List<LlmProblem> problems) async {
    throw Exception('disk full');
  }
}

class _ObservedLlmProblemRepository extends LlmProblemRepository {
  final saved = Completer<void>();

  @override
  Future<void> addAll(List<LlmProblem> problems) async {
    try {
      await super.addAll(problems);
      saved.complete();
    } on Object catch (error, stack) {
      saved.completeError(error, stack);
      rethrow;
    }
  }
}

ProblemSkeleton _skeleton({
  List<int> operands = const [12, 4],
  List<Operator> operators = const [Operator.subtract],
  int answer = 8,
}) {
  return ProblemSkeleton(
    operands: operands,
    operators: operators,
    answer: answer,
    unitHint: '个',
    difficulty: 2,
  );
}

WordProblemPreviewData _previewData(
  List<WordProblemPreviewItem> items, {
  List<WordProblemTopic> topics = const [WordProblemTopic.subtraction],
}) {
  return WordProblemPreviewData(
    grade: 2,
    semester: '上',
    topics: topics,
    items: items,
  );
}

Widget _wrap(Widget child, {List<Override> overrides = const []}) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, __) => child),
      GoRoute(
        path: '/word-problem/library',
        builder: (_, __) => const Scaffold(body: SizedBox()),
      ),
    ],
  );
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp.router(
      routerConfig: router,
      builder: appFeedbackTestBuilder,
    ),
  );
}

WordProblemPreviewItem _validItem({
  int index = 1,
  List<int> operands = const [12, 4],
  String scene = 'apples',
  bool addition = false,
  WordProblemSource source = WordProblemSource.aiScene,
}) {
  final plan = WordProblemPlanGenerator.withScene(
    _skeleton(
      operands: operands,
      operators: [addition ? Operator.add : Operator.subtract],
      answer: addition ? operands[0] + operands[1] : operands[0] - operands[1],
    ),
    addition ? WordProblemRelation.merge : WordProblemRelation.decrease,
    scene,
  );
  final rendered = WordProblemRenderer.render(plan);
  return WordProblemPreviewItem.fromGenerated(
    GeneratedWordProblem(
      plan: plan,
      topic: addition
          ? WordProblemTopic.addition
          : WordProblemTopic.subtraction,
      source: source,
      text: rendered.text,
      explanation: rendered.explanation,
      validation: WordProblemPlanRules.validate(plan),
    ),
    index: index,
  );
}

void main() {
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
  });

  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  testWidgets('多知识点预览限定所选范围，入库保留每道题自己的知识点', (tester) async {
    final addition = _validItem(addition: true);
    final subtraction = _validItem(index: 2);
    expect(
      _previewData([addition]).validationFor(addition).status,
      WordProblemValidationStatus.rejected,
    );
    final data = _previewData(
      [addition, subtraction],
      topics: const [WordProblemTopic.addition, WordProblemTopic.subtraction],
    );
    final repository = _ObservedLlmProblemRepository();
    await tester.pumpWidget(
      _wrap(
        WordProblemPreviewPage(data: data),
        overrides: [llmProblemRepositoryProvider.overrideWithValue(repository)],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('确认入库 2 题'), findsOneWidget);
    expect(find.byType(Checkbox), findsNWidgets(2));
    var saved = false;
    final saving = repository.saved.future;
    unawaited(saving.then((_) => saved = true));
    await tester.runAsync(() => tester.tap(find.text('确认入库 2 题')));
    for (var i = 0; i < 100 && !saved; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(saved, isTrue);
    await saving;
    await tester.pumpAndSettle();

    final stored = HiveBoxes.llmProblems.values.toList();
    expect(stored, hasLength(2));
    expect(stored.map((problem) => problem.topic).toSet(), {
      'addition',
      'subtraction',
    });
    expect(stored.map((problem) => problem.batchId).toSet(), hasLength(1));
    expect(stored.map((problem) => problem.questionText).toSet(), {
      addition.draft!.text,
      subtraction.draft!.text,
    });
    for (final problem in stored) {
      expect(
        WordProblemMetadata.decode(problem.generationMetadataJson)!
            .matchesContext(
              grade: problem.grade,
              semester: problem.semester,
              topic: problem.topic,
            ),
        isTrue,
      );
    }
    expect(tester.takeException(), isNull);
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('全部素材失效的本地批次明确说明来源', (tester) async {
    await tester.pumpWidget(
      _wrap(
        WordProblemPreviewPage(
          data: _previewData([
            _validItem(source: WordProblemSource.localTemplate),
          ]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('AI 未返回可用素材，本批使用本地生成。'), findsOneWidget);
    expect(find.text('本地生成 · 数量关系与计算已校验'), findsOneWidget);
    expect(find.text('确认入库 1 题'), findsOneWidget);
  });

  testWidgets('旧自由题面需要复核，篡改新版题面不可使用，两者均不默认选中', (tester) async {
    final valid = _validItem();
    final legacy = WordProblemPreviewItem(
      skeleton: valid.skeleton,
      topic: valid.topic,
      draft: valid.draft,
      rejectReason: null,
    );
    final tampered = WordProblemPreviewItem(
      skeleton: valid.skeleton,
      topic: valid.topic,
      draft: LlmWordProblemDraft(
        index: 2,
        text: '妈妈又给12个苹果，原来有4个，问小红有多少个？',
        unit: valid.draft!.unit,
        explanation: valid.draft!.explanation,
      ),
      rejectReason: null,
      generationMetadataJson: valid.generationMetadataJson,
    );
    await tester.pumpWidget(
      _wrap(WordProblemPreviewPage(data: _previewData([legacy, tampered]))),
    );
    await tester.pumpAndSettle();
    expect(find.text('需要复核'), findsOneWidget);
    expect(find.text('不可使用'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('确认入库 0 题'), findsOneWidget);
    expect(HiveBoxes.llmProblems, isEmpty);
    expect(legacy.validation.status, WordProblemValidationStatus.needsReview);
    expect(tampered.validation.status, WordProblemValidationStatus.rejected);
  });

  testWidgets('通过项默认全选，取消一项后入库数量减少', (tester) async {
    final items = [
      _validItem(),
      _validItem(index: 2, operands: [5, 3], scene: 'flowers'),
    ];

    await tester.pumpWidget(
      _wrap(WordProblemPreviewPage(data: _previewData(items))),
    );
    await tester.pumpAndSettle();

    // 概要统计文案已移除（家长自行看列表勾选）
    expect(find.textContaining('通过校验'), findsNothing);
    // 确认按钮在 AppBar 右上角，宽屏（测试默认 800x600）显示图标+文案
    expect(find.text('确认入库 2 题'), findsOneWidget);

    // 取消第一题（勾选框现靠右）
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('确认入库 1 题'), findsOneWidget);

    // 确认入库：addAll 的真实 Hive 写入须在真实异步区完成
    //（FakeAsync 区 flush 永不完成，会冻结后续导航与 tearDown）。
    await tester.runAsync(() async {
      await tester.tap(find.text('确认入库 1 题'));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(HiveBoxes.llmProblems.length, equals(1));
    final stored = HiveBoxes.llmProblems.values.single;
    expect(stored.questionText, contains('鲜花'));
    expect(stored.answer, 2);
    expect(stored.unit, '朵');
    expect(
      WordProblemMetadata.decode(stored.generationMetadataJson)!.plan.relation,
      WordProblemRelation.decrease,
    );
    expect(stored.topic, equals('subtraction'));
    expect(stored.profileId, isNotEmpty);
    expect(stored.done, isFalse);
  });

  testWidgets('丢弃题显示违规原因且不入库', (tester) async {
    final items = [
      _validItem(),
      WordProblemPreviewItem(
        skeleton: _skeleton(operands: const [6, 2], answer: 4),
        topic: WordProblemTopic.subtraction,
        draft: const LlmWordProblemDraft(
          index: 2,
          text: '商店有 6 箱牛奶，卖出 2 箱，还剩几箱？',
          unit: '个',
          explanation: '',
        ),
        rejectReason: '单位与骨架不一致：应为「个」，实际「个」',
      ),
    ];

    await tester.pumpWidget(
      _wrap(WordProblemPreviewPage(data: _previewData(items))),
    );
    await tester.pumpAndSettle();

    // 概要统计文案已移除，丢弃信息只体现在列表卡片上
    //（「丢弃原因：」在卡片内属预期展示，概要的「丢弃 N 题」不得再出现）。
    expect(find.textContaining('丢弃 '), findsNothing);
    expect(find.text('不可使用'), findsOneWidget);
    expect(find.textContaining('单位与骨架不一致'), findsOneWidget);
    // 丢弃题无勾选框
    expect(find.byType(Checkbox), findsOneWidget);
    expect(find.text('确认入库 1 题'), findsOneWidget);

    // 确认后仅 1 题入库（真实写入在真实异步区完成）
    await tester.runAsync(() async {
      await tester.tap(find.text('确认入库 1 题'));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(HiveBoxes.llmProblems.length, equals(1));
    expect(HiveBoxes.llmProblems.values.single.questionText, contains('苹果'));
  });

  testWidgets('batchId 使用微秒时间戳，连续两批入库不同', (tester) async {
    // 同一测试内两次入库：第一次确认后页面替换为题库页，
    // 经 router 重新进入预览页再入一批，比对两批 batchId。
    final item = _validItem();
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) =>
              WordProblemPreviewPage(data: _previewData([item])),
        ),
        GoRoute(
          path: '/word-problem/library',
          builder: (_, __) => const Scaffold(body: SizedBox()),
        ),
      ],
    );

    Future<void> confirmOnce() async {
      await tester.runAsync(() async {
        await tester.tap(find.text('确认入库 1 题'));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          routerConfig: router,
          builder: appFeedbackTestBuilder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 第一批入库
    await confirmOnce();
    final firstBatch = HiveBoxes.llmProblems.values.single.batchId;

    // 重新进入预览页，第二批入库
    //（router.push 返回的 Future 在路由 pop 时才 resolve，不可 await）。
    unawaited(router.push('/'));
    await tester.pumpAndSettle();
    // 第一批的顶部反馈不会拦截页面操作；推进时间让短提示退场。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await confirmOnce();
    expect(HiveBoxes.llmProblems.length, equals(2));
    final secondBatch = HiveBoxes.llmProblems.values.last.batchId;

    // batchId 是纯数字时间戳，且两批不同。
    //
    // 不要再断言位数（原先写死 `^\d{16}$` = 微秒时间戳的当前位数）：
    // 位数只是实现细节，且两批在同一微秒内完成入库时会拿到相同的值，
    // 让「两批必须不同」这个真正的意图偶发变红。真正的防碰撞手段是
    // batchId 的去重/自增逻辑，此处只锁定可观察契约。
    expect(RegExp(r'^\d+$').hasMatch(firstBatch), isTrue);
    expect(RegExp(r'^\d+$').hasMatch(secondBatch), isTrue);
    expect(secondBatch, isNot(firstBatch));
  });

  testWidgets('addAll 失败时提示入库失败、按钮恢复可点击（W2）', (tester) async {
    final item = _validItem();

    // 注入 addAll 恒抛异常的假仓储：交互链在微任务内完成，
    // 无真实 Hive 写入，不需要 runAsync。
    await tester.pumpWidget(
      _wrap(
        WordProblemPreviewPage(data: _previewData([item])),
        overrides: [
          llmProblemRepositoryProvider.overrideWithValue(
            _FailingLlmProblemRepository(),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('确认入库 1 题'));
    // `_confirm` 的第一站是 `await ensureParentAccess(context)` →
    // `access.initialize()`，之后才轮到 addAll 抛错并弹提示。
    //
    // `ParentAccessService` 是跨用例共享的全局单例，`initialize()` 串在
    // `_serial(...)` 队列上。前序用例（如上面那条）用 `runAsync` 发起的
    // 确认流程把后续挂在了**真实**时钟的定时器上，`tester.pump()` 的
    // fake 时钟推进对它无效：只有真实时间流逝才能让 `previous` 完成，
    // 本用例的 `_confirm` 才排得到。
    //
    // 因此等待必须发生在真实异步区。不用 `pumpAndSettle`（页面有常驻
    // 动画，会超时），也不用固定次数 pump（队列深度随执行顺序变化）。
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (find
          .byKey(const ValueKey('app-feedback-toast'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }

    // 失败提示出现，异常被 _confirm 捕获（不成为 unhandled exception）
    expect(find.text('入库失败，请重试'), findsOneWidget);
    // 未导航离开预览页，Hive 零写入
    expect(find.text('家长预览'), findsOneWidget);
    expect(HiveBoxes.llmProblems, isEmpty);
    // _saving 已恢复：AppBar 右上角确认按钮重新可点击
    final button = tester.widget<TextButton>(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(TextButton),
      ),
    );
    expect(button.onPressed, isNotNull);

    // 错误反馈默认 5 秒；先完成入场动画，再推进时间让提示退场。
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('入库失败，请重试'), findsNothing);

    // 第二次点击：可重试，异常再次被吞
    await tester.tap(find.text('确认入库 1 题'));
    await tester.pump();
    expect(find.text('入库失败，请重试'), findsOneWidget);
    expect(HiveBoxes.llmProblems, isEmpty);
  });
}
