// test/features/math/word_problem/word_problem_library_page_test.dart
//
// 题库管理页 widget 测试：空态引导、统计、筛选、删除。
// 说明：testWidgets 处于 FakeAsync 区，真实 Hive 落盘永不完成，
// 页面交互链会冻结在 await 上。故按 poem_quiz_page_test 先例，
// 以内存 repository override 驱动页面（Hive 真实行为由
// llm_problem_repository_test.dart 覆盖）。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/llm_problem_repository.dart';
import 'package:poemath/features/math/word_problem/word_problem_library_page.dart';
import 'package:poemath/features/math/word_problem/word_problem_providers.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../../helpers/hive_test_helper.dart';
import '../../../helpers/parent_access_test_helper.dart';

/// 内存实现：删除即时完成，getAll/stats 继承基类（基于 getAll）。
class _MemoryLlmProblemRepository extends LlmProblemRepository {
  final Map<String, LlmProblem> store = {};

  @override
  List<LlmProblem> getAll() {
    return store.values
        .where((p) => p.profileId == ProfileScope.currentId)
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  @override
  Future<void> delete(String id, {void Function()? authorize}) async {
    authorize?.call();
    ParentAccessService.instance.assertAllowed();
    store.remove(ProfileScope.key(id));
  }
}

LlmProblem _problem({
  required String id,
  required String questionText,
  String topic = 'subtraction',
  bool done = false,
  int attempts = 0,
  int correctCount = 0,
  String generationMetadataJson = '',
}) {
  return LlmProblem(
    id: id,
    profileId: 'default',
    questionText: questionText,
    unit: '个',
    operands: const [12, 4],
    operators: const ['-'],
    answer: 8,
    explanation: '',
    batchId: 'batch_1',
    createdAt: DateTime(2026, 10, 1),
    grade: 2,
    semester: '上',
    topic: topic,
    difficulty: 2,
    done: done,
    attempts: attempts,
    correctCount: correctCount,
    lastDoneAt: done ? DateTime(2026, 10, 2) : null,
    generationMetadataJson: generationMetadataJson,
  );
}

String _validSubtractionMetadata() => WordProblemMetadata(
  plan: WordProblemPlanGenerator.withScene(
    const ProblemSkeleton(
      operands: [12, 4],
      operators: [Operator.subtract],
      answer: 8,
      unitHint: '个',
      difficulty: 2,
    ),
    WordProblemRelation.decrease,
    'apples',
  ),
  source: WordProblemSource.localTemplate,
).encode();

Widget _wrap(_MemoryLlmProblemRepository repo) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, __) => const WordProblemLibraryPage()),
      GoRoute(
        path: '/word-problem/generate',
        builder: (_, __) => const Scaffold(body: SizedBox()),
      ),
      GoRoute(
        path: '/word-problem/practice',
        builder: (_, state) => Scaffold(
          body: Center(
            child: Column(
              children: [
                const Text('练习占位'),
                Text('练习题数 ${(state.extra as List<LlmProblem>?)?.length ?? 0}'),
              ],
            ),
          ),
        ),
      ),
    ],
  );
  return ProviderScope(
    overrides: [llmProblemRepositoryProvider.overrideWithValue(repo)],
    child: MaterialApp.router(routerConfig: router),
  );
}

void main() {
  setUp(() async {
    await setUpHiveForTesting();
    await HiveBoxes.settings.put('selected_grade', 2);
    lockParentForTesting();
  });

  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  testWidgets('多知识点批次展示全部分类，筛选后的批次删除仍提示完整题数', (tester) async {
    await tester.runAsync(unlockParentForTesting);
    final repo = _MemoryLlmProblemRepository()
      ..store['default_add'] = _problem(
        id: 'add',
        questionText: '苹果题',
        topic: 'addition',
      )
      ..store['default_subtract'] = _problem(
        id: 'subtract',
        questionText: '文具题',
      );
    await tester.pumpWidget(_wrap(repo));
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp('加法.*减法|减法.*加法')), findsOneWidget);
    expect(find.textContaining('共 2 题'), findsOneWidget);

    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, '加法'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('苹果题'), findsOneWidget);
    expect(find.text('文具题'), findsNothing);
    expect(find.textContaining('共 1 题'), findsOneWidget);
    await tester.tap(find.byTooltip('删除该批次'));
    await tester.pumpAndSettle();
    expect(find.text('将删除该批次的 2 道应用题，含做题记录，不可恢复。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(repo.store, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('空题库显示引导态', (tester) async {
    await tester.pumpWidget(_wrap(_MemoryLlmProblemRepository()));
    await tester.pumpAndSettle();

    expect(find.text('题库还是空的'), findsOneWidget);
    expect(find.text('去生成'), findsOneWidget);
  });

  testWidgets('未知未来版本保留题目并提示不能校验', (tester) async {
    final repo = _MemoryLlmProblemRepository()
      ..store['default_future'] = _problem(
        id: 'future',
        questionText: '未来版本的历史题目',
        generationMetadataJson: '{"schemaVersion":2}',
      );
    await tester.pumpWidget(_wrap(repo));
    await tester.pumpAndSettle();
    expect(find.text('未来版本的历史题目'), findsOneWidget);
    expect(find.text('题目版本暂不支持校验 · 请核对题意'), findsOneWidget);
    expect(repo.store.length, 1);
  });

  testWidgets('显示统计与批次分组，筛选未做后仅显示未做题', (tester) async {
    final repo = _MemoryLlmProblemRepository()
      ..store['default_p1'] = _problem(
        id: 'p1',
        questionText: '小明有 12 个苹果，吃了 4 个，还剩几个？',
        done: true,
        attempts: 2,
        correctCount: 1,
      )
      ..store['default_p2'] = _problem(
        id: 'p2',
        questionText: '花园里有 9 只蝴蝶，飞走 2 只，还剩几只？',
      );

    await tester.pumpWidget(_wrap(repo));
    await tester.pumpAndSettle();

    // 统计卡（总题数 / 已做 / 正确率）
    expect(find.text('总题数'), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    // 筛选已移入弹窗，正文仅统计卡含「已做」标签
    expect(find.text('已做'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);

    // 批次头显示真实题数与无歧义日期（修复「10/10」误读为题数）
    expect(find.textContaining('共 2 题'), findsOneWidget);
    expect(find.textContaining('10月1日'), findsOneWidget);

    // 两题均在列表
    expect(find.textContaining('苹果'), findsOneWidget);
    expect(find.textContaining('蝴蝶'), findsOneWidget);
    expect(find.textContaining('已做 2 次'), findsOneWidget);
    // 未做题已移除副标题（状态由前置图标表达），正文不再出现「未做」
    expect(find.text('未做'), findsNothing);

    // 打开筛选弹窗 → 选「未做」→ 完成关闭
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    // 弹窗内「未做」为 FilterChip（按类型定位，避免与其它文本混淆）
    await tester.tap(find.widgetWithText(FilterChip, '未做'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.textContaining('蝴蝶'), findsOneWidget);
    expect(find.textContaining('苹果'), findsNothing);
  });

  testWidgets('点击题目行跳转练习页（不再弹删除确认）', (tester) async {
    final repo = _MemoryLlmProblemRepository()
      ..store['default_p1'] = _problem(
        id: 'p1',
        questionText: '小明有 12 个苹果，吃了 4 个，还剩几个？',
      );

    await tester.pumpWidget(_wrap(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('苹果'));
    await tester.pumpAndSettle();

    // 行点击进入练习页，而非弹出删除确认
    expect(find.text('练习占位'), findsOneWidget);
    expect(find.text('删除该题'), findsNothing);
  });

  testWidgets('跨年级批次只启动当前年级题目，其他年级题目不可点击', (tester) async {
    final repo = _MemoryLlmProblemRepository()
      ..store['default_current'] = _problem(
        id: 'current',
        questionText: '当前年级的苹果题',
      )
      ..store['default_other'] = LlmProblem(
        id: 'other',
        profileId: 'default',
        questionText: '其他年级的蝴蝶题',
        unit: '只',
        operands: const [9, 2],
        operators: const ['-'],
        answer: 7,
        explanation: '',
        batchId: 'batch_1',
        createdAt: DateTime(2026, 10, 2),
        grade: 3,
        semester: '上',
        topic: 'subtraction',
        difficulty: 2,
      );

    await tester.pumpWidget(_wrap(repo));
    await tester.pumpAndSettle();

    expect(find.text('当前为2年级，仅可练习本年级题目'), findsOneWidget);
    expect(find.text('开始练习 · 1 题'), findsOneWidget);
    await tester.tap(find.textContaining('其他年级的蝴蝶题'));
    await tester.pumpAndSettle();
    expect(find.text('练习占位'), findsNothing);

    await tester.tap(find.text('开始练习 · 1 题'));
    await tester.pumpAndSettle();
    expect(find.text('练习占位'), findsOneWidget);
    expect(find.text('练习题数 1'), findsOneWidget);
  });

  testWidgets('题意元数据校验失败的题目保留管理但不能进入练习', (tester) async {
    final repo = _MemoryLlmProblemRepository()
      ..store['default_safe'] = _problem(id: 'safe', questionText: '旧版可继续练习的题目')
      ..store['default_invalid'] = _problem(
        id: 'invalid',
        questionText: '题意无法校验的题目',
        generationMetadataJson: _validSubtractionMetadata(),
      )
      ..store['default_broken'] = _problem(
        id: 'broken',
        questionText: '题意信息损坏的题目',
        generationMetadataJson: '{broken',
      );

    await tester.pumpWidget(_wrap(repo));
    await tester.pumpAndSettle();

    expect(find.text('题意或答案校验未通过，暂不能练习'), findsNWidgets(2));
    expect(find.text('开始练习 · 1 题'), findsOneWidget);
    await tester.tap(find.text('题意无法校验的题目'));
    await tester.pumpAndSettle();
    expect(find.text('练习占位'), findsNothing);
    await tester.tap(find.text('题意信息损坏的题目'));
    await tester.pumpAndSettle();
    expect(find.text('练习占位'), findsNothing);
    expect(repo.store, hasLength(3));

    await tester.tap(find.text('开始练习 · 1 题'));
    await tester.pumpAndSettle();
    expect(find.text('练习题数 1'), findsOneWidget);
  });

  testWidgets('点击单题删除按钮弹确认并删除该题', (tester) async {
    await tester.runAsync(unlockParentForTesting);
    final repo = _MemoryLlmProblemRepository()
      ..store['default_p1'] = _problem(
        id: 'p1',
        questionText: '小明有 12 个苹果，吃了 4 个，还剩几个？',
      );

    await tester.pumpWidget(_wrap(repo));
    await tester.pumpAndSettle();

    // 行尾独立删除按钮（与「删除该批次」同图标，按 tooltip 区分）
    await tester.tap(find.byTooltip('删除此题'));
    await tester.pumpAndSettle();

    expect(find.text('删除该题'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(repo.store.isEmpty, isTrue);
    expect(find.text('题库还是空的'), findsOneWidget);
  });

  testWidgets('清空题库需二次确认', (tester) async {
    await tester.runAsync(unlockParentForTesting);
    final repo = _MemoryLlmProblemRepository()
      ..store['default_p1'] = _problem(
        id: 'p1',
        questionText: '小明有 12 个苹果，吃了 4 个，还剩几个？',
      );
    await tester.pumpWidget(_wrap(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    // 取消不删除
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(repo.store.length, equals(1));

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    // 对话框内确认按钮（页面上还有一个「清空」）。
    await tester.tap(find.text('清空').last);
    await tester.pumpAndSettle();
    expect(repo.store.isEmpty, isTrue);
  });
}
