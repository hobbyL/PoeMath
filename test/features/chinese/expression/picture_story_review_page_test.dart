import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/core/services/llm/llm_explain_providers.dart';
import 'package:poemath/core/services/llm/llm_scenario.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/chinese/expression/picture_story_review_page.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_image_view.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_text_area.dart';

import '../../../helpers/hive_test_helper.dart';
import '../../../helpers/parent_access_test_helper.dart';
import '../../../helpers/picture_story_feedback_fixture.dart';
import '../../../helpers/picture_story_fixture.dart';

class _FakeSpeechRecognitionService
    implements SpeechRecognitionService, StreamingSpeechRecognitionService {
  final transcripts = StreamController<String>.broadcast(sync: true);
  int startCount = 0;
  int stopCount = 0;
  int cancelCount = 0;
  int disposeCount = 0;
  bool _recording = false;

  @override
  Stream<String> get transcriptStream => transcripts.stream;

  @override
  String get recognitionMode => 'offline';

  @override
  bool get usedFallback => false;

  @override
  bool get isRecording => _recording;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> start() async {
    startCount++;
    _recording = true;
  }

  @override
  Future<SpeechRecognitionResult> stop() async {
    stopCount++;
    _recording = false;
    return const SpeechRecognitionResult(text: '识别完成');
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
    _recording = false;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
    await transcripts.close();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late PictureStoryRepository repo;
  late SettingsRepository settings;
  late PictureStoryPracticeRecord original;
  final navigator = GlobalKey<NavigatorState>();
  setUp(() async {
    ProfileScope.reset();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await setUpHiveForTesting();
    await unlockParentForTesting();
    repo = PictureStoryRepository();
    final prompt = await repo.savePrompt(
      prompt: pictureStoryFixture(),
      profileId: 'default',
    );
    settings = SettingsRepository();
    await settings.saveLlmProviderConfig(
      id: 'review',
      name: 'review',
      baseUrl: 'https://review.example.com/v1',
      model: 'gpt-4o',
      apiKey: '',
    );
    await settings.setScenarioSelection(
      LlmScenario.pictureStoryFeedback,
      providerId: 'review',
      model: 'gpt-4o',
    );
    original = PictureStoryPracticeRecord(
      id: 'record',
      profileId: 'default',
      promptId: prompt.id,
      promptVersion: prompt.version,
      startedAt: DateTime(2026),
      status: 'completed',
      segmentsJson: '[]',
      revisionDraft: '小猫在窗前。',
      feedbackJson: '{"source":"vision","text":"这是最初的点评"}',
    );
    original.setSegments([
      const PictureStorySegment(
        id: 'audio',
        position: 0,
        audioPath: '/original.wav',
        durationSeconds: 8,
        transcript: '最初的答案',
      ),
    ]);
    await repo.save(original);
    lockParentForTesting();
  });
  tearDown(() async {
    ProfileScope.reset();
    await tearDownHiveForTesting();
  });

  Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 250 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(ready(), isTrue);
  }

  Future<void> mount(
    WidgetTester tester,
    http.Client client, {
    bool narrow = false,
    bool landscape = false,
    SpeechRecognitionService? speechService,
  }) async {
    tester.view.physicalSize = narrow
        ? const Size(320, 900)
        : landscape
        ? const Size(1280, 720)
        : const Size(800, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
      client.close();
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(settings),
          llmExplainHttpClientProvider.overrideWithValue(client),
          if (speechService != null)
            speechRecognitionServiceFactoryProvider.overrideWithValue(
              () => speechService,
            ),
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(narrow ? 2 : 1)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const PictureStoryReviewPage(recordId: 'record'),
                  ),
                ),
                child: const Text('打开记录'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开记录'));
    await tester.pumpAndSettle();
  }

  Future<void> evaluate(WidgetTester tester) async {
    await tester.ensureVisible(find.text('保存并重新点评'));
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(
      tester.element(find.text('保存并重新点评')),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('保存并重新点评')));
    await tester.pump();
  }

  http.Response valid(http.Request request) {
    final body = jsonDecode(request.body) as Map;
    final parts = (body['messages'] as List).last['content'] as List;
    final answer =
        jsonDecode(parts.first['text'] as String)['answer'] as String;
    final image = base64Decode(
      (parts.last['image_url']['url'] as String).split(',').last,
    );
    final header = ByteData.sublistView(image);
    expect((header.getUint32(16), header.getUint32(20)), (1024, 768));
    return http.Response.bytes(
      utf8.encode(pictureStoryFeedbackResponse(answer: answer)),
      200,
    );
  }

  testWidgets('窄屏大字重评保留原录音与旧版，双击只提交一版', (tester) async {
    var requests = 0;
    final held = Completer<http.Response>();
    late http.Request incoming;
    await mount(
      tester,
      MockClient((request) {
        requests++;
        incoming = request;
        return held.future;
      }),
      narrow: true,
    );
    await evaluate(tester);
    await waitFor(tester, () => requests == 1);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '正在点评…'))
          .onPressed,
      isNull,
    );
    held.complete(valid(incoming));
    await waitFor(
      tester,
      () =>
          repo.find('record')!.revisions.isNotEmpty &&
          find.byType(TextField).evaluate().isEmpty,
    );
    await tester.pumpAndSettle();
    final saved = repo.find('record')!;
    expect(saved.answerText, '小猫在窗前。');
    expect(saved.segmentsJson, original.segmentsJson);
    expect(saved.revisions.length, 2);
    expect(saved.revisions.first.answer, '最初的答案');
    expect(saved.revisions.first.feedbackJson, original.feedbackJson);
    expect(
      jsonDecode(saved.revisions.last.feedbackJson)['answer'],
      saved.answerText,
    );
    expect(find.text('问题回应：部分回应'), findsNWidgets(2));
    expect(find.textContaining('表达质量：'), findsNothing);
    expect(find.text('达标'), findsOneWidget);
    expect(requests, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('横屏重评页左侧固定题图，右侧滚动表达且操作留在右侧底部', (tester) async {
    original.revisionDraft = List.generate(
      24,
      (index) => '小猫坐在窗前，正在看窗外的鸟儿，这是第 ${index + 1} 句补充描述。',
    ).join('\n');
    await tester.runAsync(() => repo.save(original));
    await mount(
      tester,
      MockClient((request) async => valid(request)),
      landscape: true,
    );

    final image = find.byWidgetPredicate(
      (widget) => widget is PictureStoryImageView && !widget.preview,
    );
    final divider = find.byType(VerticalDivider);
    final answerScroll = find.byKey(
      const PageStorageKey<String>('review-answer-record'),
    );
    final submit = find.widgetWithText(FilledButton, '保存并重新点评');
    expect(image, findsOneWidget);
    expect(divider, findsOneWidget);
    expect(answerScroll, findsOneWidget);
    expect(submit.hitTestable(), findsOneWidget);
    final imageRect = tester.getRect(image);
    final dividerRect = tester.getRect(divider);
    final answerRect = tester.getRect(find.byType(TextField));
    final submitRect = tester.getRect(submit);
    expect(imageRect.right, lessThan(dividerRect.left));
    expect(answerRect.left, greaterThan(dividerRect.right));
    expect(submitRect.left, greaterThan(dividerRect.right));

    await tester.drag(answerScroll, const Offset(0, -220));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getRect(image), imageRect);
    expect(tester.getRect(submit), submitRect);
    expect(tester.takeException(), isNull);
  });

  testWidgets('修改页支持语音输入，实时转写并在结束后保存草稿', (tester) async {
    await tester.runAsync(
      () => HiveBoxes.settings.put('speech_recognition_mode', 'offline'),
    );
    final speech = _FakeSpeechRecognitionService();
    await mount(
      tester,
      MockClient((request) async => valid(request)),
      speechService: speech,
    );

    final voiceButton = find.widgetWithText(FilledButton, '语音输入');
    final textField = find.byType(TextField);
    expect(
      tester
          .widget<PictureStoryTextArea>(find.byType(PictureStoryTextArea))
          .key,
      const PageStorageKey<String>('review-editor-record'),
    );
    expect(
      tester.getRect(voiceButton).bottom,
      lessThan(tester.getRect(textField).top),
    );
    expect(
      tester.getRect(voiceButton).right,
      greaterThan(tester.getRect(textField).right - 40),
    );
    await tester.runAsync(() => tester.tap(find.text('语音输入')));
    await waitFor(
      tester,
      () => speech.startCount == 1 && find.text('说完了').evaluate().isNotEmpty,
    );
    speech.transcripts.add('实时转写');
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '小猫在窗前。\n实时转写',
    );

    await tester.runAsync(() => tester.tap(find.text('说完了')));
    await waitFor(
      tester,
      () =>
          speech.stopCount == 1 &&
          repo.find('record')!.revisionDraft == '小猫在窗前。\n识别完成' &&
          find.text('语音输入').evaluate().isNotEmpty,
    );
    expect(speech.disposeCount, 1);
    expect(repo.find('record')!.answerText, '最初的答案');
    expect(repo.find('record')!.feedbackJson, original.feedbackJson);
    expect(tester.takeException(), isNull);
  });

  testWidgets('清空文字持久化为空草稿，不请求模型；重新进入不恢复原答案', (tester) async {
    var requests = 0;
    await mount(
      tester,
      MockClient((request) async {
        requests++;
        return valid(request);
      }),
    );
    await tester.runAsync(() => tester.enterText(find.byType(TextField), ''));
    await waitFor(tester, () => repo.find('record')!.revisionDraft == '');
    await tester.pump();
    expect(find.text('0 字'), findsOneWidget);
    await evaluate(tester);
    expect(find.text('请填写有意义的表达文字，不能只输入空白或标点。'), findsOneWidget);
    expect(requests, 0);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开记录'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );
    expect(repo.find('record')!.answerText, '最初的答案');
    expect(find.text('0 字'), findsOneWidget);
    expect(requests, 0);
  });

  testWidgets('短回答先提醒，孩子确认后仍可重新点评', (tester) async {
    var requests = 0;
    await mount(
      tester,
      MockClient((request) async {
        requests++;
        return valid(request);
      }),
    );
    await tester.runAsync(() => tester.enterText(find.byType(TextField), '猫'));
    await waitFor(tester, () => repo.find('record')!.revisionDraft == '猫');

    await evaluate(tester);
    expect(find.text('表达比较短'), findsOneWidget);
    expect(requests, 0);
    await tester.tap(find.text('继续修改'));
    await tester.pump();
    await waitFor(tester, () => find.text('保存并重新点评').evaluate().isNotEmpty);
    expect(requests, 0);
    expect(find.byType(TextField), findsOneWidget);

    await evaluate(tester);
    await tester.tap(find.text('仍然点评'));
    await waitFor(
      tester,
      () => requests == 1 && repo.find('record')!.revisions.length == 2,
    );
    expect(requests, 1);
  });

  testWidgets('无效反馈保留修改草稿及旧版，可主动重试成功', (tester) async {
    var requests = 0;
    await mount(
      tester,
      MockClient((request) async {
        requests++;
        return requests == 1
            ? http.Response(
                '{"choices":[{"message":{"content":"invalid"}}]}',
                200,
              )
            : valid(request);
      }),
    );
    await evaluate(tester);
    await waitFor(
      tester,
      () => find.textContaining('本次未获得 AI 点评。').evaluate().isNotEmpty,
    );
    expect(repo.find('record')!.revisionDraft, '小猫在窗前。');
    expect(repo.find('record')!.feedbackJson, original.feedbackJson);
    expect(repo.find('record')!.revisions, isEmpty);
    await evaluate(tester);
    await waitFor(
      tester,
      () =>
          repo.find('record')!.revisions.length == 2 &&
          find.byType(TextField).evaluate().isEmpty,
    );
    expect(requests, 2);
  });

  for (final interruption in ['离页', '后台', '切换档案后切回']) {
    testWidgets('$interruption 后晚到的点评不覆盖草稿或旧答案', (tester) async {
      final held = Completer<http.Response>();
      http.Request? incoming;
      await mount(
        tester,
        MockClient((request) {
          incoming = request;
          return held.future;
        }),
      );
      await evaluate(tester);
      await waitFor(tester, () => incoming != null);
      if (interruption == '离页') {
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
      } else if (interruption == '后台') {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      } else {
        ProfileScope.switchTo('another');
        ProfileScope.reset();
      }
      held.complete(valid(incoming!));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(repo.find('record')!.revisionDraft, '小猫在窗前。');
      expect(repo.find('record')!.answerText, '最初的答案');
      expect(repo.find('record')!.revisions, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}
