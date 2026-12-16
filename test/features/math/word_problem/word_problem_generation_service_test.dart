import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/llm/llm_client.dart';
import 'package:poemath/core/services/llm/llm_config.dart';
import 'package:poemath/core/services/llm/llm_models.dart';
import 'package:poemath/data/repositories/ai_generation_rotation_repository.dart';
import 'package:poemath/features/math/word_problem/word_problem_generation_service.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

const config = LlmConfig(
  baseUrl: 'https://example.com',
  apiKey: 'secret',
  model: 'test',
);

class _MemoryRotationStore implements AiGenerationRotationStore {
  final _wordProblemCursors = <String, int>{};
  final _pictureStoryCursors = <String, int>{};

  @override
  Future<int> reserveWordProblemPositions({
    required String profileId,
    required int count,
  }) async {
    final start = _wordProblemCursors[profileId] ?? 0;
    _wordProblemCursors[profileId] = start + count;
    return start;
  }

  @override
  Future<int> reservePictureStoryPositions({
    required String profileId,
    required int count,
  }) async {
    final start = _pictureStoryCursors[profileId] ?? 0;
    _pictureStoryCursors[profileId] = start + count;
    return start;
  }
}

http.Response response(Object content) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'choices': [
        {
          'message': {
            'content': content is String ? content : jsonEncode(content),
          },
        },
      ],
    }),
  ),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

WordProblemGenerationService service(
  http.Client httpClient, {
  Future<void> Function(LlmConfig, String)? onModelSucceeded,
  AiGenerationRotationStore? rotationStore,
}) => WordProblemGenerationService(
  client: LlmClient(httpClient: httpClient, onModelSucceeded: onModelSucceeded),
  rotationStore: rotationStore ?? _MemoryRotationStore(),
  skeletonFactory:
      ({
        required grade,
        required semester,
        required topic,
        required count,
        DifficultyLevel difficulty = DifficultyLevel.medium,
        int? operationCount,
        Operator? requiredMixedOperator,
      }) {
        if (operationCount != null && operationCount > 1) {
          return WordProblemSkeletonGenerator.generate(
            grade: grade,
            semester: semester,
            topic: topic,
            count: count,
            difficulty: difficulty,
            operationCount: operationCount,
            requiredMixedOperator: requiredMixedOperator,
          );
        }
        return List.filled(
          count,
          const ProblemSkeleton(
            operands: [12, 4],
            operators: [Operator.add],
            answer: 16,
            unitHint: '支',
            difficulty: 1,
          ),
        );
      },
);

void main() {
  test('混合题只有一步时在调用 LLM 前明确拒绝', () async {
    var requests = 0;
    final generation = service(
      MockClient((_) async {
        requests++;
        return response(const []);
      }),
    );
    addTearDown(generation.client.close);

    await expectLater(
      generation.generate(
        config: config,
        grade: 3,
        semester: '上',
        topics: const [WordProblemTopic.mixed],
        count: 2,
        operationCounts: OperationCounts([1]),
        isActive: () => true,
      ),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.message,
          'message',
          contains('混合运算题至少需要 2 步'),
        ),
      ),
    );
    expect(requests, 0);
  });

  test('混合题步数选择含一步时剔除一步配额并返回调整提示', () async {
    final client = LlmClient(
      httpClient: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        final prompt = body['messages'].last['content'] as String;
        final candidates =
            jsonDecode(prompt.substring(prompt.indexOf('['))) as List;
        return response([
          for (final item in candidates)
            {
              'index': item['index'],
              'sceneId': item['choiceCandidates'].first['sceneId'],
              'variantId': item['choiceCandidates'].first['variantId'],
            },
        ]);
      }),
    );
    addTearDown(client.close);
    final generation = WordProblemGenerationService(
      client: client,
      skeletonFactory: WordProblemSkeletonGenerator.generate,
      rotationStore: _MemoryRotationStore(),
    );

    final items = await generation.generate(
      config: config,
      grade: 3,
      semester: '上',
      topics: const [WordProblemTopic.mixed],
      count: 5,
      operationCounts: OperationCounts([1, 2]),
      isActive: () => true,
    );

    expect(items, hasLength(5));
    expect(
      items.map((item) => item.plan.skeleton.operators.length),
      everyElement(2),
    );
    expect(items.map((item) => item.generationNotice).toSet(), {
      '混合运算题至少需要 2 步，本次忽略不适用的 1 步选项，混合题按可选的 2 步数分配。',
    });
    for (final item in items) {
      final operators = item.plan.skeleton.operators;
      expect(
        operators.any(
          (operator) =>
              operator == Operator.add || operator == Operator.subtract,
        ),
        isTrue,
      );
      expect(
        operators.any(
          (operator) =>
              operator == Operator.multiply || operator == Operator.divide,
        ),
        isTrue,
      );
    }
  });

  test('显式四步买赠题请求只包含关系与素材候选，数字由本地计划保留', () async {
    late List<dynamic> requested;
    final generation = service(
      MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        final prompt = body['messages'].last['content'] as String;
        requested = jsonDecode(prompt.substring(prompt.indexOf('['))) as List;
        return response([
          for (final item in requested)
            {
              'index': item['index'],
              'sceneId': item['choiceCandidates'].first['sceneId'],
              'variantId': item['choiceCandidates'].first['variantId'],
            },
        ]);
      }),
    );
    addTearDown(generation.client.close);

    final items = await generation.generate(
      config: config,
      grade: 3,
      semester: '上',
      topics: const [WordProblemTopic.mixed],
      count: 1,
      difficulty: DifficultyLevel.hard,
      operationCounts: OperationCounts([4]),
      isActive: () => true,
    );

    expect(requested, hasLength(1));
    expect(requested.single['relation'], 'buyNGetM');
    final candidates = requested.single['choiceCandidates'] as List<dynamic>;
    expect(candidates, isNotEmpty);
    for (final candidate in candidates) {
      expect((candidate as Map).keys.toSet(), {
        'sceneId',
        'object',
        'unit',
        'variantId',
      });
    }
    expect(items.single.plan.operationCount, 4);
    expect(items.single.plan.relation, WordProblemRelation.buyNGetM);
    expect(items.single.plan.promotionTerms, isNotNull);
    expect(items.single.plan.version, 4);
    expect(items.single.validation.canSave, isTrue);
    expect(
      WordProblemMetadata.decode(items.single.metadataJson)!
          .matchesContext(grade: 3, semester: '上', topic: 'mixed'),
      isTrue,
    );
  });

  test('仅选择四步时非混合应用题在请求LLM前明确拒绝', () async {
    var requests = 0;
    final generation = service(
      MockClient((_) async {
        requests++;
        return response(const []);
      }),
    );
    addTearDown(generation.client.close);

    await expectLater(
      generation.generate(
        config: config,
        grade: 3,
        semester: '上',
        topics: const [WordProblemTopic.addition],
        count: 1,
        operationCounts: OperationCounts([4]),
        isActive: () => true,
      ),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.message,
          'message',
          contains('四步设置时，应用题仅支持混合运算买赠题'),
        ),
      ),
    );
    expect(requests, 0);
  });

  test('未保存步数选择时，普通题自动均匀分配1至3步，混合题分配2至4步', () async {
    final client = LlmClient(
      httpClient: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        final prompt = body['messages'].last['content'] as String;
        final candidates =
            jsonDecode(prompt.substring(prompt.indexOf('['))) as List;
        return response([
          for (final item in candidates)
            {
              'index': item['index'],
              'sceneId': item['choiceCandidates'].first['sceneId'],
              'variantId': item['choiceCandidates'].first['variantId'],
            },
        ]);
      }),
    );
    addTearDown(client.close);
    final generation = WordProblemGenerationService(
      client: client,
      skeletonFactory: WordProblemSkeletonGenerator.generate,
      rotationStore: _MemoryRotationStore(),
    );

    final addition = await generation.generate(
      config: config,
      grade: 3,
      semester: '上',
      topics: const [WordProblemTopic.addition],
      count: 20,
      isActive: () => true,
    );
    final additionCounts = <int, int>{};
    for (final item in addition) {
      additionCounts.update(
        item.plan.skeleton.operators.length,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    expect(additionCounts, {1: 7, 2: 7, 3: 6});

    final mixed = await generation.generate(
      config: config,
      grade: 3,
      semester: '上',
      topics: const [WordProblemTopic.mixed],
      count: 20,
      isActive: () => true,
    );
    expect(mixed.map((item) => item.plan.operationCount).toSet(), {2, 3, 4});
    expect(
      mixed.map((item) => item.plan.operationCount).where((n) => n == 2),
      hasLength(7),
    );
    expect(
      mixed.map((item) => item.plan.operationCount).where((n) => n == 3),
      hasLength(7),
    );
    expect(
      mixed.map((item) => item.plan.operationCount).where((n) => n == 4),
      hasLength(6),
    );
    for (final item in mixed) {
      if (item.plan.operationCount == 4) {
        expect(item.plan.relation, WordProblemRelation.buyNGetM);
        continue;
      }
      final operators = item.plan.skeleton.operators;
      expect(
        operators.any(
          (operator) =>
              operator == Operator.add || operator == Operator.subtract,
        ),
        isTrue,
      );
      expect(
        operators.any(
          (operator) =>
              operator == Operator.multiply || operator == Operator.divide,
        ),
        isTrue,
      );
    }
  });

  test('自定义应用题提示词进入真实素材请求及格式修复，保留候选和本地数学校验', () async {
    final systemPrompts = <String>[];
    final generation = service(
      MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final messages = body['messages'] as List<dynamic>;
        systemPrompts.add((messages.first as Map)['content'] as String);
        if (systemPrompts.length == 1) return response('格式需要修复');
        final text = (messages.last as Map)['content'] as String;
        final candidates =
            jsonDecode(text.substring(text.indexOf('['))) as List;
        return response([
          for (final item in candidates)
            {
              'index': item['index'],
              'sceneId': item['choiceCandidates'].first['sceneId'],
              'variantId': item['choiceCandidates'].first['variantId'],
            },
        ]);
      }),
    );
    addTearDown(generation.client.close);
    final items = await generation.generate(
      config: config,
      grade: 2,
      semester: '上',
      topics: [WordProblemTopic.addition],
      count: 2,
      operationCounts: OperationCounts([1]),
      isActive: () => true,
      promptOverride: '  优先选择公园里的花草情境  ',
    );
    expect(systemPrompts, hasLength(2));
    expect(systemPrompts.first, startsWith('优先选择公园里的花草情境\n\n'));
    expect(systemPrompts.last, systemPrompts.first);
    expect(systemPrompts.first, contains('index、sceneId、variantId'));
    expect(systemPrompts.first, contains('必须从每题候选中选择'));
    expect(items, hasLength(2));
    for (final item in items) {
      expect(item.source, WordProblemSource.aiScene);
      expect(item.validation.canSave, isTrue);
      expect(item.plan.skeleton.answer, 16);
    }
  });

  test('多知识点共享总题数、均匀交错出题并保留各题课程信息', () async {
    var requests = 0;
    String? capturedPrompt;
    final client = LlmClient(
      httpClient: MockClient((request) async {
        requests++;
        final body = jsonDecode(request.body) as Map;
        final prompt = body['messages'].last['content'] as String;
        capturedPrompt = prompt;
        final candidates =
            jsonDecode(prompt.substring(prompt.indexOf('['))) as List;
        return response([
          for (final item in candidates)
            {
              'index': item['index'],
              'sceneId': item['choiceCandidates'].first['sceneId'],
              'variantId': item['choiceCandidates'].first['variantId'],
            },
        ]);
      }),
    );
    addTearDown(client.close);
    final random = Random(2026);
    final generation = WordProblemGenerationService(
      client: client,
      rotationStore: _MemoryRotationStore(),
      skeletonFactory:
          ({
            required grade,
            required semester,
            required topic,
            required count,
            DifficultyLevel difficulty = DifficultyLevel.medium,
            int? operationCount,
            Operator? requiredMixedOperator,
          }) => WordProblemSkeletonGenerator.generate(
            grade: grade,
            semester: semester,
            topic: topic,
            count: count,
            difficulty: difficulty,
            random: random,
            operationCount: operationCount,
            requiredMixedOperator: requiredMixedOperator,
          ),
    );
    final items = await generation.generate(
      config: config,
      grade: 3,
      semester: '上',
      topics: [...WordProblemTopic.values, WordProblemTopic.addition],
      count: 7,
      isActive: () => true,
    );

    expect(requests, 1);
    expect(capturedPrompt, startsWith('小学3年级上学期，加法、减法、乘法、除法、混合运算。'));
    expect(items, hasLength(7));
    expect(
      items
          .where((item) => item.plan.operationCount == 4)
          .map((item) => item.topic),
      [WordProblemTopic.mixed],
      reason: '多知识点均分后混合主题只分到一题，也应保留四步买赠题',
    );
    expect(items.map((item) => item.topic), [
      WordProblemTopic.addition,
      WordProblemTopic.subtraction,
      WordProblemTopic.multiplication,
      WordProblemTopic.division,
      WordProblemTopic.mixed,
      WordProblemTopic.addition,
      WordProblemTopic.subtraction,
    ]);
    for (final item in items) {
      expect(item.source, WordProblemSource.aiScene);
      expect(item.validation.canSave, isTrue);
      expect(
        WordProblemMetadata.decode(item.metadataJson)!
            .matchesContext(grade: 3, semester: '上', topic: item.topic.name),
        isTrue,
      );
    }
  });

  test('空知识点、无法覆盖全部知识点的数量及未学知识点不发送AI请求', () async {
    var requests = 0;
    final generation = service(
      MockClient((request) async {
        requests++;
        return response([]);
      }),
    );
    addTearDown(generation.client.close);
    for (final (grade, topics, count) in [
      (2, <WordProblemTopic>[], 5),
      (2, [WordProblemTopic.addition, WordProblemTopic.subtraction], 1),
      (2, [WordProblemTopic.addition], 21),
      (1, [WordProblemTopic.division], 5),
    ]) {
      await expectLater(
        generation.generate(
          config: config,
          grade: grade,
          semester: '上',
          topics: topics,
          count: count,
          isActive: () => true,
        ),
        throwsArgumentError,
      );
    }
    expect(requests, 0);
  });

  test('连续生成按游标轮换候选，同一批次首选组合不重复', () async {
    final rotation = _MemoryRotationStore();
    final selected = <String>[];
    final generation = service(
      MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final prompt = (body['messages'] as List).last['content'] as String;
        final candidates =
            jsonDecode(prompt.substring(prompt.indexOf('['))) as List;
        final choices = [
          for (final item in candidates)
            {
              'index': item['index'],
              'sceneId': item['choiceCandidates'].first['sceneId'],
              'variantId': item['choiceCandidates'].first['variantId'],
            },
        ];
        selected.addAll([
          for (final choice in choices)
            '${choice['sceneId']}/${choice['variantId']}',
        ]);
        return response(choices);
      }),
      rotationStore: rotation,
    );
    addTearDown(generation.client.close);

    final batches = <List<GeneratedWordProblem>>[];
    for (var i = 0; i < 2; i++) {
      batches.add(
        await generation.generate(
          config: config,
          grade: 2,
          semester: '上',
          topics: const [WordProblemTopic.addition],
          count: 3,
          isActive: () => true,
        ),
      );
    }

    expect(batches.map((batch) => batch.length), [3, 3]);
    expect(selected.take(3).toSet(), hasLength(3));
    expect(selected.skip(3).toSet(), hasLength(3));
    expect(
      selected.take(3).toSet().intersection(selected.skip(3).toSet()),
      isEmpty,
    );
    expect(
      batches.expand((batch) => batch).map((item) => item.source),
      everyElement(WordProblemSource.aiScene),
    );
  });

  test('修复请求排除已接受的场景变体组合，模型重复回复不会重复入选', () async {
    final requestItems = <List<Map<String, dynamic>>>[];
    var calls = 0;
    final generation = service(
      MockClient((request) async {
        calls++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final content = (body['messages'] as List).last['content'] as String;
        final items = (jsonDecode(
          content.substring(content.indexOf('[')),
        ) as List).cast<Map<String, dynamic>>();
        requestItems.add(items);
        if (calls == 1) {
          final first = items.first['choiceCandidates'].first;
          return response([
            for (final item in items)
              {
                'index': item['index'],
                'sceneId': first['sceneId'],
                'variantId': first['variantId'],
              },
          ]);
        }
        return response([
          for (final item in items)
            {
              'index': item['index'],
              'sceneId': item['choiceCandidates'].first['sceneId'],
              'variantId': item['choiceCandidates'].first['variantId'],
            },
        ]);
      }),
    );
    addTearDown(generation.client.close);

    final generated = await generation.generate(
      config: config,
      grade: 2,
      semester: '上',
      topics: const [WordProblemTopic.addition],
      count: 3,
      isActive: () => true,
    );

    expect(calls, 2);
    final acceptedPair = requestItems.first.first['choiceCandidates'].first;
    expect(
      requestItems.last
          .expand((item) => item['choiceCandidates'] as List)
          .any(
            (candidate) =>
                candidate['sceneId'] == acceptedPair['sceneId'] &&
                candidate['variantId'] == acceptedPair['variantId'],
          ),
      isFalse,
    );
    expect(
      generated
          .map((item) => '${item.plan.sceneId}/${item.plan.variantId}')
          .toSet(),
      hasLength(3),
    );
    expect(generated.every((item) => item.validation.canSave), isTrue);
  });

  test('二年级混合题经AI更换情境后保留乘除配比、版本和课程校验', () async {
    final client = LlmClient(
      httpClient: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        final prompt = body['messages'].last['content'] as String;
        final choices =
            jsonDecode(prompt.substring(prompt.indexOf('['))) as List;
        return response([
          for (final item in choices)
            {
              'index': item['index'],
              'sceneId': item['choiceCandidates'].first['sceneId'],
              'variantId': item['choiceCandidates'].first['variantId'],
            },
        ]);
      }),
    );
    addTearDown(client.close);
    final random = Random(2026);
    final generation = WordProblemGenerationService(
      client: client,
      rotationStore: _MemoryRotationStore(),
      skeletonFactory:
          ({
            required grade,
            required semester,
            required topic,
            required count,
            DifficultyLevel difficulty = DifficultyLevel.medium,
            int? operationCount,
            Operator? requiredMixedOperator,
          }) => WordProblemSkeletonGenerator.generate(
            grade: grade,
            semester: semester,
            topic: topic,
            count: count,
            difficulty: difficulty,
            random: random,
            operationCount: operationCount,
            requiredMixedOperator: requiredMixedOperator,
          ),
    );
    for (final semester in ['上', '下']) {
      final items = await generation.generate(
        config: config,
        grade: 2,
        semester: semester,
        topics: const [WordProblemTopic.mixed],
        count: 5,
        difficulty: DifficultyLevel.hard,
        operationCounts: OperationCounts([2]),
        isActive: () => true,
      );
      expect(items, hasLength(5));
      expect(
        items.where(
          (item) => item.plan.relation == WordProblemRelation.groupedChange,
        ),
        hasLength(inInclusiveRange(2, 3)),
      );
      for (final item in items) {
        expect(item.source, WordProblemSource.aiScene);
        expect(item.plan.version, 2);
        expect(item.plan.sceneId, isNotEmpty);
        final metadata = WordProblemMetadata.decode(item.metadataJson)!;
        expect(
          metadata.matchesContext(grade: 2, semester: semester, topic: 'mixed'),
          isTrue,
        );
        final skeleton = item.plan.skeleton;
        expect(skeleton.operators, hasLength(2));
        expect(
          skeleton.operators.last,
          anyOf(Operator.multiply, Operator.divide),
        );
        final b = skeleton.operands[1], c = skeleton.operands[2];
        final intermediate = skeleton.operators.last == Operator.multiply
            ? b * c
            : b ~/ c;
        expect(
          item.explanation,
          contains('$b ${skeleton.operators.last.symbol} $c = $intermediate'),
        );
        expect(
          item.text,
          contains(
            skeleton.operators.last == Operator.multiply
                ? '每${WordProblemCatalog.find(item.plan.sceneId)!.group}有'
                : '平均分成',
          ),
        );
      }
    }
  });

  const crossProvider = LlmConfig(
    baseUrl: 'https://first.example',
    apiKey: 'first',
    model: 'A',
    models: ['A', 'B'],
    fallbacks: [
      LlmConfig(
        baseUrl: 'https://second.example',
        apiKey: 'second',
        model: 'A',
        models: ['A', 'C'],
      ),
    ],
  );

  test('跨供应商共用N+2预算，全部无效时本地补齐不提升', () async {
    final attempts = <String>[];
    final promoted = <String>[];
    final generation = service(
      MockClient((request) async {
        attempts.add(
          '${request.url.host}:${(jsonDecode(request.body) as Map)['model']}',
        );
        return response('invalid JSON');
      }),
      onModelSucceeded: (_, model) async => promoted.add(model),
    );
    addTearDown(generation.client.close);
    final items = await generation.generate(
      config: crossProvider,
      grade: 2,
      semester: '上',
      topics: const [WordProblemTopic.addition],
      count: 2,
      isActive: () => true,
    );
    expect(attempts, [
      'first.example:A',
      'first.example:B',
      'second.example:A',
      'second.example:C',
      'second.example:C',
      'second.example:C',
    ]);
    expect(
      items.map((item) => item.source),
      everyElement(WordProblemSource.localTemplate),
    );
    expect(promoted, isEmpty);
  });

  for (final lastFails in [false, true]) {
    test('跨供应商保留有效位置，仅请求缺失题；末供应商${lastFails ? '失败也保留' : '成功后提升'}', () async {
      final attempts = <String>[];
      final indexes = <List<int>>[];
      final promoted = <String>[];
      final generation = service(
        MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          final model = body['model'] as String;
          attempts.add('${request.url.host}:$model');
          final prompt = body['messages'].last['content'] as String;
          indexes.add(
            (jsonDecode(prompt.substring(prompt.indexOf('['))) as List)
                .map((item) => item['index'] as int)
                .toList(),
          );
          if (request.url.host == 'first.example' && model == 'B') {
            return http.Response('', 401);
          }
          if (request.url.host == 'second.example' && lastFails) {
            return http.Response('', 503);
          }
          final requested = (jsonDecode(
            prompt.substring(prompt.indexOf('[')),
          ) as List).cast<Map<String, dynamic>>();
          final index = request.url.host == 'first.example' ? 1 : 2;
          final item = requested.singleWhere((item) => item['index'] == index);
          final option = (item['choiceCandidates'] as List).first as Map;
          return response([
            {
              'index': index,
              'sceneId': option['sceneId'],
              'variantId': option['variantId'],
            },
          ]);
        }),
        onModelSucceeded: (provider, model) async =>
            promoted.add('${Uri.parse(provider.baseUrl).host}:$model'),
      );
      addTearDown(generation.client.close);
      final items = await generation.generate(
        config: crossProvider,
        grade: 2,
        semester: '上',
        topics: const [WordProblemTopic.addition],
        count: 2,
        isActive: () => true,
      );
      expect(
        attempts,
        lastFails
            ? [
                'first.example:A',
                'first.example:B',
                'second.example:A',
                'second.example:C',
              ]
            : ['first.example:A', 'first.example:B', 'second.example:A'],
      );
      expect(
        indexes,
        lastFails
            ? [
                [1, 2],
                [2],
                [2],
                [2],
              ]
            : [
                [1, 2],
                [2],
                [2],
              ],
      );
      expect(items.map((item) => item.source), [
        WordProblemSource.aiScene,
        lastFails ? WordProblemSource.localTemplate : WordProblemSource.aiScene,
      ]);
      expect(promoted, lastFails ? isEmpty : ['second.example:A']);
    });
  }

  const multi = LlmConfig(
    baseUrl: 'https://example.com',
    apiKey: 'secret',
    model: 'A',
    models: ['A', 'B', 'C'],
  );

  test('多模型共享N+2预算，完全本地补齐不提升默认', () async {
    final models = <String>[];
    final promoted = <String>[];
    final generation = service(
      MockClient((request) async {
        models.add((jsonDecode(request.body) as Map)['model'] as String);
        return response('invalid JSON');
      }),
      onModelSucceeded: (_, model) async => promoted.add(model),
    );
    addTearDown(generation.client.close);
    final items = await generation.generate(
      config: multi,
      grade: 2,
      semester: '上',
      topics: const [WordProblemTopic.addition],
      count: 2,
      isActive: () => true,
    );
    expect(models, ['A', 'B', 'C', 'C', 'C']);
    expect(
      items.map((item) => item.source),
      everyElement(WordProblemSource.localTemplate),
    );
    expect(promoted, isEmpty);
  });

  test('HTTP失败切换，保留有效素材且后续模型只补缺失题', () async {
    final models = <String>[];
    final indexes = <List<int>>[];
    final promoted = <String>[];
    final generation = service(
      MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        final model = body['model'] as String;
        models.add(model);
        final prompt = body['messages'].last['content'] as String;
        indexes.add(
          (jsonDecode(prompt.substring(prompt.indexOf('['))) as List)
              .map((item) => item['index'] as int)
              .toList(),
        );
        if (model == 'A') return http.Response('', 503);
        final requested = (jsonDecode(
          prompt.substring(prompt.indexOf('[')),
        ) as List).cast<Map<String, dynamic>>();
        final index = model == 'B' ? 1 : 2;
        final item = requested.singleWhere((item) => item['index'] == index);
        final option = (item['choiceCandidates'] as List).first as Map;
        return response([
          {
            'index': index,
            'sceneId': option['sceneId'],
            'variantId': option['variantId'],
          },
        ]);
      }),
      onModelSucceeded: (_, model) async => promoted.add(model),
    );
    addTearDown(generation.client.close);
    final items = await generation.generate(
      config: multi,
      grade: 2,
      semester: '上',
      topics: const [WordProblemTopic.addition],
      count: 2,
      isActive: () => true,
    );
    expect(models, ['A', 'B', 'C']);
    expect(indexes, [
      [1, 2],
      [1, 2],
      [2],
    ]);
    expect(items.map((item) => item.plan.sceneId).toSet(), hasLength(2));
    expect(
      items.map((item) => item.source),
      everyElement(WordProblemSource.aiScene),
    );
    expect(promoted, ['C']);
  });

  test('候选失败后取消，不请求下一模型', () async {
    var active = true;
    var calls = 0;
    final generation = service(
      MockClient((_) async {
        calls++;
        active = false;
        return http.Response('', 503);
      }),
    );
    addTearDown(generation.client.close);
    await expectLater(
      generation.generate(
        config: multi,
        grade: 2,
        semester: '上',
        topics: const [WordProblemTopic.addition],
        count: 1,
        isActive: () => active,
      ),
      throwsA(isA<LlmGenerationCancelled>()),
    );
    expect(calls, 1);
  });

  test('模型响应期间切换档案后不返回原档案生成结果', () async {
    final generation = service(
      MockClient((_) async {
        ProfileScope.switchTo('child-b');
        return response([
          {'index': 1, 'sceneId': 'pencils', 'variantId': 'standard'},
        ]);
      }),
    );
    addTearDown(() {
      ProfileScope.reset();
      generation.client.close();
    });

    await expectLater(
      generation.generate(
        config: config,
        grade: 2,
        semester: '上',
        topics: const [WordProblemTopic.addition],
        count: 1,
        isActive: () => true,
      ),
      throwsA(isA<LlmGenerationCancelled>()),
    );
  });

  test('模型只选素材，题面数字和完整讲解由本地生成', () async {
    late http.Request request;
    final generation = service(
      MockClient((r) async {
        request = r;
        return response([
          {'index': '1', 'sceneId': 'pencils', 'variantId': 'alternate'},
        ]);
      }),
    );
    final items = await generation.generate(
      config: config,
      grade: 2,
      semester: '上',
      topics: const [WordProblemTopic.addition],
      count: 1,
      isActive: () => true,
    );
    expect(items.single.source, WordProblemSource.aiScene);
    expect(items.single.text, startsWith('活动准备时，'));
    expect(items.single.text, contains('12支铅笔'));
    expect(items.single.text, contains('4支'));
    expect(items.single.explanation, contains('12 + 4 = 16'));
    expect(
      WordProblemMetadata.decode(items.single.metadataJson)!
          .plan
          .skeleton
          .answer,
      16,
    );
    expect(request.body, isNot(contains('secret')));
    final body = jsonDecode(request.body) as Map;
    expect(body['max_tokens'], 500);
    expect(body['messages'].last['content'], contains('小学2年级上学期'));
    generation.client.close();
  });

  test('有效部分保留，缺题和重复index有限重试后本地补齐并标注', () async {
    var calls = 0;
    final requestedIndexes = <List<int>>[];
    final generation = service(
      MockClient((request) async {
        calls++;
        final body = jsonDecode(request.body) as Map;
        final content = body['messages'].last['content'] as String;
        requestedIndexes.add(
          (jsonDecode(content.substring(content.indexOf('['))) as List)
              .map((item) => item['index'] as int)
              .toList(),
        );
        return response([
          if (calls == 1)
            {'index': 1, 'sceneId': 'books', 'variantId': 'standard'},
          {'index': 2, 'sceneId': 'pencils', 'variantId': 'standard'},
          {'index': 2, 'sceneId': 'cards', 'variantId': 'alternate'},
          {
            'index': 3,
            'sceneId': ['water'],
            'variantId': 'standard',
          },
        ]);
      }),
    );
    final items = await generation.generate(
      config: config,
      grade: 2,
      semester: '上',
      topics: const [WordProblemTopic.addition],
      count: 3,
      isActive: () => true,
    );
    expect(calls, 3);
    expect(requestedIndexes, [
      [1, 2, 3],
      [2, 3],
      [2, 3],
    ]);
    expect(items.map((i) => i.source), [
      WordProblemSource.aiScene,
      WordProblemSource.localTemplate,
      WordProblemSource.localTemplate,
    ]);
    expect(items.first.plan.sceneId, 'books');
    expect(items.every((i) => i.validation.canSave), isTrue);
    generation.client.close();
  });

  test('自由题面注入及错误格式不被采用，三次后使用本地合法题', () async {
    var calls = 0;
    final generation = service(
      MockClient((_) async {
        calls++;
        return calls == 1
            ? response('not JSON')
            : response([
                {
                  'index': 1,
                  'sceneId': 'pencils',
                  'variantId': 'standard',
                  'text': '送给同学4支却做加法',
                },
              ]);
      }),
    );
    final item = (await generation.generate(
      config: config,
      grade: 2,
      semester: '上',
      topics: const [WordProblemTopic.addition],
      count: 1,
      isActive: () => true,
    )).single;
    expect(calls, 3);
    expect(item.source, WordProblemSource.localTemplate);
    expect(item.text, isNot(contains('送给同学')));
    expect(item.validation.canSave, isTrue);
    generation.client.close();
  });

  test('鉴权错误不重试或本地伪装成功，取消晚到响应不再请求', () async {
    var calls = 0;
    var generation = service(
      MockClient((_) async {
        calls++;
        return http.Response('', 401);
      }),
    );
    await expectLater(
      generation.generate(
        config: config,
        grade: 2,
        semester: '上',
        topics: const [WordProblemTopic.addition],
        count: 1,
        isActive: () => true,
      ),
      throwsA(isA<LlmAuthError>()),
    );
    expect(calls, 1);
    generation.client.close();
    var active = true;
    calls = 0;
    generation = service(
      MockClient((_) async {
        calls++;
        active = false;
        return response('bad JSON');
      }),
    );
    await expectLater(
      generation.generate(
        config: config,
        grade: 2,
        semester: '上',
        topics: const [WordProblemTopic.addition],
        count: 1,
        isActive: () => active,
      ),
      throwsA(isA<LlmGenerationCancelled>()),
    );
    expect(calls, 1);
    generation.client.close();
  });
}
