import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/llm/llm_explain_providers.dart';
import 'package:poemath/core/services/llm/llm_config.dart';
import 'package:poemath/core/services/llm/llm_scenario.dart';
import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/core/theme/typography_tokens.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/picture_story_evaluation.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/features/chinese/expression/picture_story_audio_service.dart';
import 'package:poemath/features/chinese/expression/picture_story_practice_page.dart';
import 'package:poemath/features/chinese/expression/providers/picture_story_providers.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_guidance.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_image_view.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_text_area.dart';

import '../../../helpers/pet_collection_test_support.dart';
import '../../../helpers/hive_test_helper.dart';
import '../../../helpers/parent_access_test_helper.dart';
import '../../../helpers/picture_story_fixture.dart';
import '../../../helpers/picture_story_feedback_fixture.dart';
import '../../../helpers/recording_learning_activity_repository.dart';
import '../../../helpers/app_feedback_test_host.dart';

String _feedbackResponseFor(
  String answer, {
  bool met = true,
  String? pictureStatus,
}) {
  final evaluation = pictureStoryFeedbackFixture(answer: answer);
  if (!met || pictureStatus != null) {
    final picture = (evaluation['dimensions'] as List).first as Map;
    picture['status'] = pictureStatus ?? 'developing';
    picture['evidence'] = '';
  }
  return jsonEncode({
    'choices': [
      {
        'message': {'role': 'assistant', 'content': jsonEncode(evaluation)},
      },
    ],
  });
}

class _VisionSettings extends SettingsRepository {
  @override
  Future<LlmConfig?> readLlmConfigForScenario(LlmScenario scenario) async =>
      const LlmConfig(
        baseUrl: 'https://llm.example.com',
        apiKey: '',
        model: 'gpt-4o-mini',
      );
}

class _Speech
    implements
        SpeechRecognitionService,
        StreamingSpeechRecognitionService,
        RetainedAudioSpeechRecognitionService {
  final partials = StreamController<String>.broadcast();
  Completer<void>? initialization;
  Completer<void>? starting;
  Completer<SpeechRecognitionResult>? stopping;
  Object? initializationError;
  int initialized = 0;
  int starts = 0;
  int stops = 0;
  int cancellations = 0;
  int disposals = 0;
  bool active = false;

  @override
  bool get isRecording => active;
  @override
  Stream<String> get transcriptStream => partials.stream;
  @override
  String get recognitionMode => 'sentence';
  @override
  bool get usedFallback => false;

  @override
  Future<void> initialize() async {
    initialized++;
    await initialization?.future;
    if (initializationError != null) throw initializationError!;
  }

  @override
  Future<void> start() async {
    starts++;
    await starting?.future;
    active = true;
  }

  @override
  Future<SpeechRecognitionResult> stop() async {
    stops++;
    active = false;
    return await stopping?.future ??
        const SpeechRecognitionResult(text: '孩子的表达');
  }

  @override
  Uint8List takeLastAudio() => Uint8List(64);

  @override
  Future<void> cancel() async {
    cancellations++;
    active = false;
  }

  @override
  Future<void> dispose() async {
    disposals++;
    active = false;
    await partials.close();
  }

  void release() {
    if (initialization != null && !initialization!.isCompleted) {
      initialization!.complete();
    }
    if (starting != null && !starting!.isCompleted) {
      starting!.complete();
    }
    if (stopping != null && !stopping!.isCompleted) {
      stopping!.complete(const SpeechRecognitionResult(text: 'late result'));
    }
  }
}

class _Audio extends PictureStoryAudioService {
  Completer<String>? nextSave;
  final held = <Completer<String>>[];
  final deleted = <String>[];
  int saves = 0;
  bool failDelete = false;
  @override
  Future<String> savePcm16({required String id, required Uint8List pcm}) async {
    expect(pcm, Uint8List(64));
    saves++;
    final pending = nextSave;
    nextSave = null;
    if (pending != null) {
      held.add(pending);
      return pending.future;
    }
    return '/synthetic-audio/$id.wav';
  }

  @override
  Future<void> delete(String path) async {
    if (failDelete) throw StateError('synthetic delete failure');
    deleted.add(path);
  }
}

class _Repository extends PictureStoryRepository {
  _Repository(this.ioZone);
  final Zone ioZone;
  Completer<void>? nextSave;
  Completer<void>? nextCompletedSave;
  bool failHeldSave = false;
  bool failCompletedSave = false;
  int completedSaves = 0;
  final held = <Completer<void>>[];
  final writes = <Future<void>>[];
  @override
  Future<void> save(
    PictureStoryPracticeRecord record, {
    void Function()? check,
  }) {
    final completion = Completer<void>();
    final snapshot = record.copy();
    final isCompleted = snapshot.status == 'completed';
    if (isCompleted) completedSaves++;
    final completedPending = isCompleted ? nextCompletedSave : null;
    final pending = completedPending ?? nextSave;
    if (completedPending != null) {
      nextCompletedSave = null;
    } else {
      nextSave = null;
    }
    final fail = completedPending != null
        ? failCompletedSave
        : pending != null && failHeldSave;
    if (pending != null) held.add(pending);
    final saving = ioZone.run<Future<void>>(() async {
      try {
        await pending?.future;
        if (fail) throw StateError('synthetic delayed write failure');
        await super.save(snapshot, check: check);
        completion.complete();
      } on Object catch (error, stack) {
        completion.completeError(error, stack);
      }
    });
    writes.add(saving);
    return completion.future;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final channels = <String>{};
  final playerCalls = <String>[];
  Completer<void>? prepareAudio;
  late _Repository repository;
  late RecordingLearningActivityRepository activityRepository;
  late _Audio audio;
  late List<_Speech> speeches;
  late List<_Speech> queued;
  late String promptId;

  void changeLifecycle(AppLifecycleState target) {
    if (binding.lifecycleState == target) return;
    if (target == AppLifecycleState.resumed) {
      if (binding.lifecycleState == AppLifecycleState.paused) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      }
      if (binding.lifecycleState == AppLifecycleState.hidden) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      }
      binding.handleAppLifecycleStateChanged(target);
      return;
    }
    if (binding.lifecycleState == AppLifecycleState.detached) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    if (binding.lifecycleState == AppLifecycleState.resumed) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    }
    if (target == AppLifecycleState.inactive) return;
    if (binding.lifecycleState == AppLifecycleState.inactive) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    }
    if (target == AppLifecycleState.hidden) return;
    if (binding.lifecycleState == AppLifecycleState.hidden) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    }
    if (target == AppLifecycleState.detached) {
      binding.handleAppLifecycleStateChanged(target);
    }
  }

  void mockChannel(String name) {
    channels.add(name);
    messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
  }

  setUpAll(() async {
    mockChannel('xyz.luan/audioplayers.global');
    mockChannel('xyz.luan/audioplayers.global/events');
    channels.add('xyz.luan/audioplayers');
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      (call) async {
        playerCalls.add(call.method);
        if (call.method == 'create') {
          final id =
              (call.arguments as Map<dynamic, dynamic>)['playerId'] as String;
          mockChannel('xyz.luan/audioplayers/events/$id');
        }
        if (call.method == 'setSourceUrl') {
          await prepareAudio?.future;
          final id =
              (call.arguments as Map<dynamic, dynamic>)['playerId'] as String;
          ServicesBinding.instance.channelBuffers.push(
            'xyz.luan/audioplayers/events/$id',
            const StandardMethodCodec().encodeSuccessEnvelope({
              'event': 'audio.onPrepared',
              'value': true,
            }),
            (_) {},
          );
        }
        if (call.method == 'getCurrentPosition' ||
            call.method == 'getDuration') {
          return 0;
        }
        return null;
      },
    );
    // 全局初始化不能绑定首个用例的 FakeAsync，否则后续播放会等待旧域。
    await AudioPlayer.global.ensureInitialized();
  });
  tearDownAll(() {
    for (final channel in channels) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), null);
    }
  });
  setUp(() async {
    playerCalls.clear();
    prepareAudio = null;
    changeLifecycle(AppLifecycleState.resumed);
    await setUpHiveForTesting();
    await HiveBoxes.settings.putAll({
      SettingsRepository.pictureStoryAiReviewEnabledKey: false,
      for (final mode in SpeechRecognitionMode.values)
        '${SettingsRepository.speechRecognitionConsentPrefix}${mode.name}':
            SettingsRepository.speechRecognitionConsentVersion,
    });
    await unlockParentForTesting();
    await SettingsRepository().migratePictureStoryFeedbackSelection();
    repository = _Repository(Zone.current);
    activityRepository = RecordingLearningActivityRepository();
    promptId = (await repository.savePrompt(
      prompt: pictureStoryFixture(),
      profileId: 'default',
    )).id;
    lockParentForTesting();
    audio = _Audio();
    speeches = [];
    queued = [];
  });
  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  Future<void> mount(
    WidgetTester tester, {
    http.Client? client,
    SettingsRepository? settings,
  }) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final speech in speeches) {
        speech.release();
      }
      for (final pending in audio.held) {
        if (!pending.isCompleted) {
          pending.complete('/synthetic-audio/cleanup.wav');
        }
      }
      for (final pending in repository.held) {
        if (!pending.isCompleted) pending.complete();
      }
      await tester.pump();
      await tester.runAsync(() async {
        for (final saving in repository.writes) {
          try {
            await saving;
          } on Object {
            /* The page handles write failures. */
          }
        }
      });
      await tester.pump();
      await drainHiveWritesForTesting(tester);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (client != null)
            llmExplainHttpClientProvider.overrideWithValue(client),
          if (client != null)
            settingsRepositoryProvider.overrideWithValue(
              settings ?? _VisionSettings(),
            ),
          pictureStoryRepositoryProvider.overrideWithValue(repository),
          learningActivityRepositoryProvider.overrideWithValue(
            activityRepository,
          ),
          pictureStoryAudioServiceProvider.overrideWithValue(audio),
          speechRecognitionServiceFactoryProvider.overrideWithValue(() {
            final speech = queued.isEmpty ? _Speech() : queued.removeAt(0);
            speeches.add(speech);
            return speech;
          }),
        ],
        child: MaterialApp(
          builder: appFeedbackTestBuilder,
          home: PictureStoryPracticePage(promptId: promptId),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() => repository.writes.first);
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.widgetWithText(FilledButton, label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> waitUntil(WidgetTester tester, bool Function() ready) async {
    for (var attempt = 0; attempt < 200 && !ready(); attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(ready(), isTrue);
  }

  Future<void> background(
    WidgetTester tester, [
    AppLifecycleState state = AppLifecycleState.paused,
  ]) async {
    changeLifecycle(state);
    await tester.pump();
  }

  Future<void> foreground(WidgetTester tester) async {
    changeLifecycle(AppLifecycleState.resumed);
    await tester.pump();
  }

  testWidgets('横屏练习左侧显示题图和问题，右侧始终显示回答区', (tester) async {
    await mount(tester);
    tester.view.physicalSize = const Size(900, 520);
    await tester.pumpAndSettle();

    final image = find.byWidgetPredicate(
      (widget) => widget is PictureStoryImageView && !widget.preview,
    );
    final blurredBackdrop = find.byWidgetPredicate(
      (widget) => widget is PictureStoryImageView && widget.preview,
    );
    final guidance = find.byType(PictureStoryGuidance);
    final answer = find.text('我的表达');
    final divider = find.byType(VerticalDivider);
    final recordButton = find.widgetWithText(FilledButton, '说一说');
    expect(image, findsOneWidget);
    expect(blurredBackdrop, findsOneWidget);
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(guidance, findsOneWidget);
    expect(answer, findsOneWidget);
    expect(
      find.byKey(const ValueKey('picture-story-scene-image')),
      findsNothing,
    );
    expect(
      tester.getRect(image).bottom,
      lessThan(tester.getRect(guidance).top),
    );
    expect(
      tester.getRect(guidance).right,
      lessThan(tester.getRect(answer).left),
    );
    expect(find.text('观察线索'), findsOneWidget);
    expect(
      tester.getRect(divider).right,
      lessThan(tester.getRect(recordButton).left),
    );
    expect(find.text('回答会显示在这里，点击下方“说一说”开始表达。'), findsOneWidget);
    expect(recordButton.hitTestable(), findsOneWidget);
    final imageRect = tester.getRect(image);
    await tester.drag(find.byType(ListView).first, const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(tester.getRect(image), imageRect);
    expect(tester.takeException(), isNull);
  });

  testWidgets('横屏回答自动切换题目并展开当前题，同一时刻只展开一段', (tester) async {
    await mount(tester);
    tester.view.physicalSize = const Size(900, 520);
    await tester.pumpAndSettle();
    await foreground(tester);

    Future<void> recordOneSegment(String question) async {
      await tap(tester, '说一说');
      await waitUntil(
        tester,
        () => speeches.isNotEmpty && speeches.last.active,
      );
      await tap(tester, '说好了');
      await waitUntil(
        tester,
        () =>
            find.widgetWithText(ExpansionTile, question).evaluate().isNotEmpty,
      );
    }

    await recordOneSegment('小猫在哪里？');
    expect(find.text('观察问题 2/2'), findsOneWidget);
    await tester.pumpAndSettle();
    await recordOneSegment('它在做什么？');
    expect(find.widgetWithText(ExpansionTile, '小猫在哪里？'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, '它在做什么？'), findsOneWidget);
    expect(find.byType(PictureStoryTextArea), findsOneWidget);
    expect(find.textContaining('对应问题'), findsNothing);
    expect(find.textContaining(' 秒'), findsOneWidget);

    final firstQuestionTile = find.widgetWithText(ExpansionTile, '小猫在哪里？');
    await tester.ensureVisible(firstQuestionTile);
    await tester.pumpAndSettle();
    await tester.tap(firstQuestionTile);
    await tester.pumpAndSettle();
    expect(find.byType(PictureStoryTextArea), findsOneWidget);
    final firstSection = tester.widget<ExpansionTile>(
      find.widgetWithText(ExpansionTile, '小猫在哪里？'),
    );
    final firstTextArea = tester.widget<TextField>(
      find.descendant(
        of: find.byType(PictureStoryTextArea),
        matching: find.byType(TextField),
      ),
    );
    expect(
      (firstSection.title as Text).style,
      Theme.of(tester.element(find.text('小猫在哪里？'))).textTheme.bodySmall,
    );
    expect(firstTextArea.style, isNotNull);
    expect(firstTextArea.style?.fontSize, TypographyTokens.fsLabel);
    await tester.ensureVisible(find.widgetWithText(ExpansionTile, '它在做什么？'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ExpansionTile, '它在做什么？'));
    await tester.pumpAndSettle();
    expect(find.byType(PictureStoryTextArea), findsOneWidget);
    expect(find.byTooltip('播放'), findsOneWidget);
    expect(find.byTooltip('删除这段'), findsOneWidget);
    expect(find.textContaining('对应问题'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖屏我的表达自动展开当前题且同一时刻只展开一题', (tester) async {
    await mount(tester);
    tester.view.physicalSize = const Size(440, 900);
    await tester.pumpAndSettle();
    await foreground(tester);

    Future<void> recordForQuestion(String question) async {
      await tap(tester, '说一说');
      await waitUntil(
        tester,
        () => speeches.isNotEmpty && speeches.last.active,
      );
      await tap(tester, '说好了');
      await waitUntil(
        tester,
        () =>
            find.widgetWithText(ExpansionTile, question).evaluate().isNotEmpty,
      );
    }

    await recordForQuestion('小猫在哪里？');
    expect(find.text('观察问题 2/2'), findsOneWidget);
    expect(find.byType(PictureStoryTextArea), findsNothing);
    await tester.tap(find.text('上一问'));
    await tester.pumpAndSettle();
    expect(find.text('观察问题 1/2'), findsOneWidget);
    expect(find.byType(PictureStoryTextArea), findsOneWidget);

    await tester.tap(find.text('下一问'));
    await tester.pumpAndSettle();
    await recordForQuestion('它在做什么？');
    await tester.pumpAndSettle();
    expect(find.byType(PictureStoryTextArea), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, '小猫在哪里？'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, '它在做什么？'), findsOneWidget);

    await tester.ensureVisible(find.widgetWithText(ExpansionTile, '小猫在哪里？'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ExpansionTile, '小猫在哪里？'));
    await tester.pumpAndSettle();
    expect(find.byType(PictureStoryTextArea), findsOneWidget);
    await tester.ensureVisible(find.widgetWithText(ExpansionTile, '它在做什么？'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ExpansionTile, '它在做什么？'));
    await tester.pumpAndSettle();
    expect(find.byType(PictureStoryTextArea), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐题回答同一题的多次回答合并到一个题目折叠项', (tester) async {
    await mount(tester);
    await foreground(tester);

    Future<void> recordCurrentQuestion(int expectedCount) async {
      await tap(tester, '说一说');
      await waitUntil(
        tester,
        () => speeches.isNotEmpty && speeches.last.active,
      );
      await tap(tester, '说好了');
      await waitUntil(
        tester,
        () =>
            HiveBoxes.pictureStoryPractice.values.single.segments.length ==
            expectedCount,
      );
    }

    await recordCurrentQuestion(1);
    await tester.tap(find.text('上一问'));
    await tester.pumpAndSettle();
    await recordCurrentQuestion(2);
    expect(find.widgetWithText(ExpansionTile, '小猫在哪里？'), findsOneWidget);
    expect(find.byType(PictureStoryTextArea), findsNothing);
    await tester.tap(find.widgetWithText(ExpansionTile, '小猫在哪里？'));
    await tester.pumpAndSettle();
    expect(find.byType(PictureStoryTextArea), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('退出后再次进入恢复同题的有内容草稿', (tester) async {
    await mount(tester);
    await foreground(tester);

    await tap(tester, '说一说');
    await waitUntil(tester, () => speeches.isNotEmpty && speeches.last.active);
    await tap(tester, '说好了');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.segments.length == 1,
    );
    final draftId = HiveBoxes.pictureStoryPractice.values.single.id;

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await drainHiveWritesForTesting(tester);

    await mount(tester);
    expect(HiveBoxes.pictureStoryPractice.length, 1);
    expect(HiveBoxes.pictureStoryPractice.values.single.id, draftId);
    expect(find.widgetWithText(ExpansionTile, '小猫在哪里？'), findsOneWidget);
    expect(find.byType(PictureStoryTextArea), findsNothing);

    await tester.tap(find.text('上一问'));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '孩子的表达');
    expect(tester.takeException(), isNull);
  });

  testWidgets('自由讲述草稿重新进入后恢复模式并自动展开唯一回答项', (tester) async {
    await mount(tester);
    await foreground(tester);
    await tester.tap(find.text('自由讲述'));
    await tester.pumpAndSettle();
    await tap(tester, '说一说');
    await waitUntil(tester, () => speeches.isNotEmpty && speeches.last.active);
    await tap(tester, '说好了');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.segments.length == 1,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await drainHiveWritesForTesting(tester);

    await mount(tester);
    final modeSelector = tester.widget<SegmentedButton<bool>>(
      find.byType(SegmentedButton<bool>),
    );
    expect(modeSelector.selected, {false});
    expect(find.widgetWithText(ExpansionTile, '自由讲述'), findsOneWidget);
    expect(find.byType(PictureStoryTextArea), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未录音点击完成显示可见提示，不完成记录或请求点评', (tester) async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('', 500);
    });
    addTearDown(client.close);
    await mount(tester, client: client);
    await foreground(tester);
    tester.view.physicalSize = const Size(400, 700);
    await tester.pump();
    final submitButton = find.widgetWithText(FilledButton, '完成练习');
    expect(tester.widget<FilledButton>(submitButton).onPressed, isNotNull);
    await tester.tap(submitButton);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('请先点击“说一说”，录制一段表达。'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('请先点击“说一说”，录制一段表达。'), findsOneWidget);
    expect(HiveBoxes.pictureStoryPractice.values.single.status, 'draft');
    expect(repository.completedSaves, 0);
    expect(requests, 0);
    expect(speeches, isEmpty);
  });

  testWidgets('所有非前台状态取消录音和60秒计时，回来后须再次主动开始', (tester) async {
    await mount(tester);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.detached,
    ]) {
      await foreground(tester);
      await tap(tester, '说一说');
      final speech = speeches.last;
      expect(speech.active, isTrue);
      await background(tester, state);
      expect(speech.cancellations, greaterThanOrEqualTo(1));
      expect(speech.active, isFalse);
      await tester.pump(const Duration(seconds: 65));
      expect(speech.stops, 0);
      await foreground(tester);
      expect(find.widgetWithText(FilledButton, '说好了'), findsNothing);
      expect(speech.active, isFalse);
    }
    expect(audio.saves, 0);
  });

  testWidgets('准备态阻止双击，初始化晚到不能在后台开始录音', (tester) async {
    final speech = _Speech()..initialization = Completer<void>();
    queued.add(speech);
    await mount(tester);
    await tap(tester, '说一说');
    await tap(tester, '正在准备…');
    expect(speeches, [speech]);
    expect(speech.initialized, 1);
    await background(tester);
    speech.initialization!.complete();
    await tester.pump();
    expect(speech.starts, 0);
    expect(speech.active, isFalse);
    await foreground(tester);
    await tap(tester, '说一说');
    expect(speeches.last.active, isTrue);
  });

  testWidgets('旧启动晚完成会再次取消自身，不影响前台新录音', (tester) async {
    final old = _Speech()..starting = Completer<void>();
    queued.add(old);
    await mount(tester);
    await tap(tester, '说一说');
    await background(tester);
    await foreground(tester);
    await tap(tester, '说一说');
    final current = speeches.last;
    old.starting!.complete();
    await tester.pump();
    expect(old.active, isFalse);
    expect(current.active, isTrue);
    expect(current.cancellations, 0);
    expect(find.widgetWithText(FilledButton, '说好了'), findsOneWidget);
  });

  testWidgets('旧识别结果晚到不能保存音频或结束新录音', (tester) async {
    final old = _Speech()..stopping = Completer<SpeechRecognitionResult>();
    queued.add(old);
    await mount(tester);
    await tap(tester, '说一说');
    await tap(tester, '说好了');
    await background(tester);
    await foreground(tester);
    await tap(tester, '说一说');
    old.stopping!.complete(const SpeechRecognitionResult(text: '过期识别文本'));
    await tester.pump();
    expect(audio.saves, 0);
    expect(find.text('过期识别文本'), findsNothing);
    expect(speeches.last.active, isTrue);
    expect(find.widgetWithText(FilledButton, '说好了'), findsOneWidget);
  });

  testWidgets('音频保存晚到只清理未引用新文件，不改变当前录音与草稿', (tester) async {
    final pending = Completer<String>();
    audio.nextSave = pending;
    await mount(tester);
    await tap(tester, '说一说');
    await tap(tester, '说好了');
    expect(audio.saves, 1);
    await background(tester);
    await foreground(tester);
    await tap(tester, '说一说');
    pending.complete('/synthetic-audio/late.wav');
    await tester.pump();
    expect(audio.deleted, ['/synthetic-audio/late.wav']);
    expect(HiveBoxes.pictureStoryPractice.values.single.segments, isEmpty);
    expect(find.byType(TextField), findsNothing);
    expect(speeches.last.active, isTrue);
  });

  testWidgets('已经保存的片段在后续录音后台取消后完整保留', (tester) async {
    await mount(tester);
    await tap(tester, '说一说');
    await tap(tester, '说好了');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.segments.length == 1,
    );
    final before = HiveBoxes.pictureStoryPractice.values.single.segmentsJson;
    await tap(tester, '说一说');
    await background(tester);
    await foreground(tester);
    await tester.runAsync(() => repository.writes.last);
    expect(HiveBoxes.pictureStoryPractice.values.single.segmentsJson, before);
    expect(audio.deleted, isEmpty);
    expect(find.widgetWithText(ExpansionTile, '小猫在哪里？'), findsOneWidget);
    expect(find.text('第 1 段 · 1 秒'), findsNothing);
    expect(find.widgetWithText(FilledButton, '说好了'), findsNothing);
  });

  testWidgets('旧草稿保存失败晚返回不覆盖新录音状态和消息', (tester) async {
    final pending = Completer<void>();
    await mount(tester);
    repository.nextSave = pending;
    repository.failHeldSave = true;
    await tap(tester, '说一说');
    await tap(tester, '说好了');
    await tap(tester, '说一说');
    pending.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    expect(speeches.last.active, isTrue);
    expect(find.widgetWithText(FilledButton, '说好了'), findsOneWidget);
    expect(find.text('练习暂时没有保存，请检查设备空间后重试'), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('离页期间启动晚返回取消自身，不能setState或留下计时器', (tester) async {
    final speech = _Speech()..starting = Completer<void>();
    queued.add(speech);
    await mount(tester);
    await tap(tester, '说一说');
    await tester.pumpWidget(const SizedBox.shrink());
    speech.starting!.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 65));
    expect(speech.active, isFalse);
    expect(speech.disposals, 1);
    expect(speech.stops, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('初始化失败释放准备状态，可用新会话重试', (tester) async {
    queued.add(
      _Speech()
        ..initializationError = const SpeechRecognitionException('合成初始化失败'),
    );
    await mount(tester);
    await tap(tester, '说一说');
    expect(find.widgetWithText(FilledButton, '说一说'), findsOneWidget);
    expect(find.text('合成初始化失败'), findsOneWidget);
    await tap(tester, '说一说');
    expect(speeches.last.active, isTrue);
    expect(find.widgetWithText(FilledButton, '说好了'), findsOneWidget);
  });

  Future<void> expandFirstAnswer(WidgetTester tester) async {
    // Recording now expands the active answer automatically. Avoid toggling
    // that tile closed when the helper is used to prepare an edit assertion.
    if (find.byType(TextField).evaluate().isNotEmpty) return;
    final freeNarration = find.widgetWithText(ExpansionTile, '自由讲述');
    final guidedQuestion = find.widgetWithText(ExpansionTile, '小猫在哪里？');
    final tile = freeNarration.evaluate().isNotEmpty
        ? freeNarration
        : guidedQuestion;
    expect(tile, findsOneWidget);
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }

  Future<void> recordSegment(
    WidgetTester tester, {
    http.Client? client,
    SettingsRepository? settings,
    bool guided = false,
    bool reviewEnabled = false,
    String transcript = '小猫坐在窗前。',
  }) async {
    if (reviewEnabled) {
      await tester.runAsync(
        () => HiveBoxes.settings.put(
          SettingsRepository.pictureStoryAiReviewEnabledKey,
          true,
        ),
      );
    }
    await mount(tester, client: client, settings: settings);
    if (!guided) {
      await tester.tap(find.text('自由讲述'));
      await tester.pumpAndSettle();
    }
    await tap(tester, '说一说');
    speeches.last.stopping = Completer<SpeechRecognitionResult>()
      ..complete(SpeechRecognitionResult(text: transcript));
    await tap(tester, '说好了');
    await waitUntil(
      tester,
      () =>
          HiveBoxes.pictureStoryPractice.values.single.segments.length == 1 &&
          tester
                  .widget<FilledButton>(
                    find.widgetWithText(FilledButton, '说一说'),
                  )
                  .onPressed !=
              null,
    );
    await expandFirstAnswer(tester);
  }

  testWidgets('竖屏完成结果默认显示题图', (tester) async {
    await recordSegment(tester);
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);

    final image = find.byWidgetPredicate(
      (widget) => widget is PictureStoryImageView && !widget.preview,
    );
    expect(image, findsOneWidget);
    expect(find.text('本次表达'), findsOneWidget);
    expect(find.text('完成'), findsNothing);
    expect(find.text('再讲一遍'), findsOneWidget);
    expect(find.text('修改表达并重新点评'), findsOneWidget);
    expect(
      tester.getRect(image).top,
      lessThan(tester.getRect(find.text('练习已完成')).top),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('横屏完成结果左侧固定题图，右侧滚动且底部操作固定', (tester) async {
    final longAnswer =
        '小猫坐在窗前。${List.generate(24, (index) => '窗外第${index + 1}只小鸟从树枝上飞过。').join()}';
    await recordSegment(tester, transcript: longAnswer);
    tester.view.physicalSize = const Size(900, 520);
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);

    final image = find.byWidgetPredicate(
      (widget) => widget is PictureStoryImageView && !widget.preview,
    );
    final imageRect = tester.getRect(image);
    final retell = find.text('再讲一遍');
    final review = find.text('修改表达并重新点评');
    final retellRect = tester.getRect(retell);
    final reviewRect = tester.getRect(review);
    expect(image, findsOneWidget);
    expect(find.text('完成'), findsNothing);
    expect(retell, findsOneWidget);
    expect(review, findsOneWidget);
    expect(retellRect.left, greaterThan(imageRect.right));
    expect(reviewRect.left, greaterThan(imageRect.right));
    expect(
      retellRect.bottom,
      greaterThan(tester.view.physicalSize.height * .85),
    );
    expect(reviewRect.bottom, closeTo(retellRect.bottom, 1));

    await tester.drag(find.byType(ListView).first, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(tester.getRect(image), imageRect);
    expect(tester.getRect(retell).bottom, closeTo(retellRect.bottom, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('自由讲述录音后自动展开唯一回答区域', (tester) async {
    await mount(tester);
    await tester.tap(find.text('自由讲述'));
    await tester.pumpAndSettle();
    await tap(tester, '说一说');
    await tap(tester, '说好了');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.segments.length == 1,
    );
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ExpansionTile, '自由讲述'), findsOneWidget);
    expect(find.text('第 1 段 · 1 秒').hitTestable(), findsOneWidget);
    final freeNarrationTile = tester.widget<ExpansionTile>(
      find.widgetWithText(ExpansionTile, '自由讲述'),
    );
    final freeNarrationShape = freeNarrationTile.shape! as Border;
    expect(freeNarrationShape.top.color, isNot(Colors.transparent));
    expect(freeNarrationShape.bottom.color, Colors.transparent);

    await tap(tester, '说一说');
    await tap(tester, '说好了');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.segments.length == 2,
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ExpansionTile, '自由讲述'), findsOneWidget);
    expect(find.text('第 2 段 · 1 秒').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐题漏答仍按整体内容验收，不要求逐题全部回应', (tester) async {
    final answer = '小猫坐在窗前。';
    final fixture = pictureStoryFeedbackFixture(answer: answer);
    final questions = fixture['questions'] as List;
    (questions.first as Map<String, Object?>)
      ..['coverage'] = 'answered'
      ..['status'] = 'met'
      ..['evidence'] = answer;
    (questions.last as Map<String, Object?>)
      ..['coverage'] = 'missing'
      ..['status'] = 'developing'
      ..['evidence'] = '';
    final client = MockClient((_) async {
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'role': 'assistant', 'content': jsonEncode(fixture)},
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(client.close);
    await recordSegment(
      tester,
      guided: true,
      client: client,
      reviewEnabled: true,
      transcript: answer,
    );
    final saved = HiveBoxes.pictureStoryPractice.values.single;
    expect(saved.segments.single.questionIndex, 0);
    expect(find.text('已单独回答 1/2 题'), findsOneWidget);
    await tester.tap(find.text('下一问'));
    await tester.pump();
    expect(find.text('这道题还没有单独关联的回答。'), findsOneWidget);
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);
    final completed = HiveBoxes.pictureStoryPractice.values.single;
    expect(completed.status, 'completed');
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(completed.feedbackJson),
      PictureStoryAchievementStatus.met,
    );
    expect(find.text('AI 表达点评'), findsOneWidget);
    expect(completed.segments.single.questionIndex, 0);
    expect(repository.completedSaves, 1);
  });

  testWidgets('追加录音准备、录制和识别时禁用完成入口，识别完成后恢复', (tester) async {
    await recordSegment(tester);
    final completionButtons = find.widgetWithText(FilledButton, '完成练习');
    final complete = tester
        .widget<FilledButton>(completionButtons.first)
        .onPressed!;
    void expectCompletionEnabled(bool enabled) {
      final buttons = tester.widgetList<FilledButton>(completionButtons);
      expect(buttons, hasLength(1));
      for (final button in buttons) {
        expect(button.onPressed, enabled ? isNotNull : isNull);
      }
    }

    final speech = _Speech()
      ..initialization = Completer<void>()
      ..stopping = Completer<SpeechRecognitionResult>();
    queued.add(speech);
    await tap(tester, '说一说');
    expectCompletionEnabled(false);
    complete();
    await tester.pump();
    expect(repository.completedSaves, 0);

    speech.initialization!.complete();
    await tester.pump();
    expect(speech.active, isTrue);
    expectCompletionEnabled(false);

    await tap(tester, '说好了');
    expectCompletionEnabled(false);
    expect(repository.completedSaves, 0);

    speech.stopping!.complete(const SpeechRecognitionResult(text: '第二段表达'));
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.segments.length == 2,
    );
    expectCompletionEnabled(true);
    expect(HiveBoxes.pictureStoryPractice.values.single.status, 'draft');
    expect(repository.completedSaves, 0);

    await background(tester);
    expectCompletionEnabled(false);
    await foreground(tester);
    expectCompletionEnabled(true);
  });

  testWidgets('验收和完成同次保存，重复点击只完成一次，缺录音保留文字', (tester) async {
    await tester.runAsync(
      () => selectPetForTest(PetCollectionRepository(), 'tiger'),
    );
    final client = MockClient((_) async {
      return http.Response(
        pictureStoryFeedbackResponse(answer: '小猫坐在窗前。'),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(client.close);
    await recordSegment(tester, client: client, reviewEnabled: true);
    final complete = tester
        .widget<FilledButton>(
          find.widgetWithIcon(FilledButton, Icons.done_all_outlined),
        )
        .onPressed!;
    complete();
    complete();
    await tester.pump();
    await waitUntil(
      tester,
      () =>
          find.text('练习已完成').evaluate().isNotEmpty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
    final saved = HiveBoxes.pictureStoryPractice.values.single;
    final feedback = jsonDecode(saved.feedbackJson) as Map<String, dynamic>;
    expect(saved.status, 'completed');
    expect(jsonDecode(saved.petRewardIntentJson!)['petId'], 'tiger');
    expect(
      jsonDecode(saved.petRewardIntentJson!)['activityId'],
      'picture-story:${saved.id}',
    );
    expect(repository.completedSaves, 1);
    expect(
      activityRepository.records.values.single.activityType,
      'pictureStoryExpression',
    );
    expect(feedback['source'], 'vision');
    expect(feedback['achievementStatus'], 'met');
    expect(find.text('达标'), findsOneWidget);
    expect(find.text('AI 表达点评'), findsOneWidget);
    expect(find.text('小猫坐在窗前。'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('第 1 段录音'));
    await waitUntil(
      tester,
      () => find.text('录音文件已清理，文字记录仍然保留').evaluate().isNotEmpty,
    );
    await background(tester);
    await foreground(tester);
    expect(find.text('练习已完成'), findsOneWidget);
    expect(repository.completedSaves, 1);
  });

  testWidgets('主动清空转写文字后不能完成或本地验收，录音仍保留', (tester) async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('', 500);
    });
    addTearDown(client.close);
    await recordSegment(tester, client: client, transcript: '孩子的表达');
    expect(find.text('5 字'), findsAtLeastNWidgets(1));
    await tester.enterText(find.byType(TextField), '');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.answerText.isEmpty,
    );
    expect(find.text('0 字'), findsAtLeastNWidgets(1));
    await tester.tap(find.byTooltip('完成练习').first);
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('请填写表达文字，不能只输入空白或标点。'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('请填写表达文字，不能只输入空白或标点。'), findsOneWidget);
    final saved = HiveBoxes.pictureStoryPractice.values.single;
    expect(saved.status, 'draft');
    expect(saved.segments.single.answerText, '');
    expect(saved.segments.single.transcript, '孩子的表达');
    expect(saved.segments.single.audioPath, isNotEmpty);
    expect(requests, 0);
  });

  testWidgets('短答案按具体画面内容验收，不因有效字数少而出现绕过确认', (tester) async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response(
        pictureStoryFeedbackResponse(answer: '猫'),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(client.close);
    await recordSegment(tester, client: client, reviewEnabled: true);
    await tester.enterText(find.byType(TextField), '小猫');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.answerText == '小猫',
    );
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);
    expect(find.text('检查一下表达'), findsNothing);
    expect(requests, 1);
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(
        HiveBoxes.pictureStoryPractice.values.single.feedbackJson,
      ),
      PictureStoryAchievementStatus.met,
    );
  });

  testWidgets('任意重复字符未通过时保留草稿，修改后重新验收才能完成', (tester) async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      final response = requests == 1
          ? _feedbackResponseFor('哈哈哈哈', met: false)
          : _feedbackResponseFor('小猫坐在窗前。');
      return http.Response(
        response,
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(client.close);
    await recordSegment(tester, client: client, reviewEnabled: true);
    await tester.enterText(find.byType(TextField), '哈哈哈哈');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.answerText == '哈哈哈哈',
    );
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(
      tester,
      () => find.textContaining('整体表达还需要补充或调整').evaluate().isNotEmpty,
    );
    expect(HiveBoxes.pictureStoryPractice.values.single.status, 'draft');
    expect(repository.completedSaves, 0);
    expect(activityRepository.records, isEmpty);

    await tester.enterText(find.byType(TextField), '小猫坐在窗前。');
    await waitUntil(
      tester,
      () =>
          HiveBoxes.pictureStoryPractice.values.single.answerText == '小猫坐在窗前。',
    );
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);
    expect(requests, 2);
    expect(HiveBoxes.pictureStoryPractice.values.single.status, 'completed');
    expect(activityRepository.records, hasLength(1));
  });

  testWidgets('未配置点评模型时本地验收仍可完成练习', (tester) async {
    await recordSegment(tester, reviewEnabled: true);
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);

    final saved = HiveBoxes.pictureStoryPractice.values.single;
    expect(saved.status, 'completed');
    expect(
      PictureStoryAchievementStatus.fromFeedbackJson(saved.feedbackJson),
      PictureStoryAchievementStatus.met,
    );
    expect(jsonDecode(saved.feedbackJson)['source'], 'local');
    expect(activityRepository.records, hasLength(1));
  });

  testWidgets('关闭 AI 评审时直接完成，不调用 AI 或本地验收', (tester) async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('', 503);
    });
    addTearDown(client.close);
    await recordSegment(tester, client: client, transcript: '今天天气很好，我们一起出门。');

    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);

    final saved = HiveBoxes.pictureStoryPractice.values.single;
    expect(requests, 0);
    expect(saved.status, 'completed');
    expect(saved.feedbackJson, isEmpty);
    expect(find.text('达标情况'), findsNothing);
    expect(find.text('正在 AI 评审这段表达…'), findsNothing);
    expect(activityRepository.records, hasLength(1));
  });

  testWidgets('AI 点评请求失败时回退本地验收，不丢失完成能力', (tester) async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('', 503);
    });
    addTearDown(client.close);
    await recordSegment(tester, client: client, reviewEnabled: true);
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);

    final saved = HiveBoxes.pictureStoryPractice.values.single;
    expect(requests, 1);
    expect(saved.status, 'completed');
    expect(jsonDecode(saved.feedbackJson)['source'], 'local');
    expect(activityRepository.records, hasLength(1));
  });

  testWidgets('AI 暂无法判断时回退本地验收', (tester) async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response(
        _feedbackResponseFor('小猫坐在窗前。', pictureStatus: 'uncertain'),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(client.close);
    await recordSegment(tester, client: client, reviewEnabled: true);
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);

    final saved = HiveBoxes.pictureStoryPractice.values.single;
    expect(requests, 1);
    expect(saved.status, 'completed');
    expect(jsonDecode(saved.feedbackJson)['source'], 'local');
  });

  testWidgets('实时识别、最终转写和手动修改同步更新字数，保存原转写', (tester) async {
    await mount(tester);
    await tap(tester, '说一说');
    speeches.single.partials.add('小猫\n看书。');
    await tester.pump();
    expect(find.text('5 字'), findsOneWidget);
    await tap(tester, '说好了');
    await waitUntil(
      tester,
      () => find.widgetWithText(ExpansionTile, '小猫在哪里？').evaluate().isNotEmpty,
    );
    await tester.tap(find.widgetWithText(ExpansionTile, '小猫在哪里？'));
    await tester.pumpAndSettle();
    await waitUntil(tester, () => find.byType(TextField).evaluate().isNotEmpty);
    expect(find.text('5 字'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '猫\n睡觉。');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.answerText == '猫\n睡觉。',
    );
    expect(find.text('4 字'), findsOneWidget);
    final segment =
        HiveBoxes.pictureStoryPractice.values.single.segments.single;
    expect(segment.transcript, '孩子的表达');
    expect(segment.editedText, '猫\n睡觉。');
  });

  testWidgets('完成保存失败保留草稿及重试，成功后才显示结果', (tester) async {
    final pending = Completer<void>();
    repository.nextCompletedSave = pending;
    repository.failCompletedSave = true;
    await recordSegment(tester);
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => repository.held.isNotEmpty);
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
    pending.complete();
    await waitUntil(
      tester,
      () => find.text('练习暂时没有保存，请检查设备空间后重试').evaluate().isNotEmpty,
    );
    expect(HiveBoxes.pictureStoryPractice.values.single.status, 'draft');
    expect(find.text('练习已完成'), findsNothing);
    await tester.tap(find.byTooltip('完成练习').first);
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);
    expect(HiveBoxes.pictureStoryPractice.values.single.status, 'completed');
  });

  testWidgets('完成写入前退后台取消旧结果，回来可重新完成', (tester) async {
    final pending = Completer<void>();
    repository.nextCompletedSave = pending;
    await recordSegment(tester);
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(tester, () => repository.held.isNotEmpty);
    await background(tester);
    pending.complete();
    await tester.runAsync(() => repository.writes.last);
    await foreground(tester);
    expect(HiveBoxes.pictureStoryPractice.values.single.status, 'draft');
    expect(find.text('练习已完成'), findsNothing);
    await tester.tap(find.byTooltip('完成练习').first);
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 验收可接受本地规则未匹配的自然表达并保存同一份反馈', (tester) async {
    const dynamicAnswer = '她在窗边观察外面。';
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response(
        pictureStoryFeedbackResponse(answer: dynamicAnswer),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(client.close);
    await recordSegment(
      tester,
      client: client,
      reviewEnabled: true,
      transcript: dynamicAnswer,
    );
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(
      tester,
      () =>
          find.text('练习已完成').evaluate().isNotEmpty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
    final saved = HiveBoxes.pictureStoryPractice.values.single;
    final feedback = jsonDecode(saved.feedbackJson) as Map;
    expect(requests, 1);
    expect(saved.status, 'completed');
    expect(feedback['source'], 'vision');
    expect(feedback['achievementStatus'], 'met');
    expect(feedback['answer'], saved.answerText);
    expect(find.text('AI 表达点评'), findsOneWidget);
    expect(activityRepository.records, hasLength(1));
  });
  testWidgets('删除片段保存失败保留文本和音频，重试成功才删除', (tester) async {
    await recordSegment(tester);
    final before = HiveBoxes.pictureStoryPractice.values.single.copy();
    final held = Completer<void>();
    repository.nextSave = held;
    repository.failHeldSave = true;
    final button = find.widgetWithIcon(IconButton, Icons.delete_outline);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.delete_outline),
          )
          .onPressed,
      isNotNull,
    );
    await tester.tap(button);
    await tester.pump();
    expect(tester.widget<IconButton>(button).onPressed, isNull);
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
    expect(audio.deleted, isEmpty);
    held.complete();
    await waitUntil(
      tester,
      () => tester.widget<IconButton>(button).onPressed != null,
    );
    expect(
      HiveBoxes.pictureStoryPractice.values.single.segmentsJson,
      before.segmentsJson,
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '小猫坐在窗前。',
    );
    expect(audio.deleted, isEmpty);
    expect(find.text('已删除这一段录音'), findsNothing);
    expect(find.text('练习暂时没有保存，请检查设备空间后重试'), findsOneWidget);
    await tester.tap(button);
    await waitUntil(tester, () => audio.deleted.isNotEmpty);
    expect(HiveBoxes.pictureStoryPractice.values.single.segments, isEmpty);
    expect(audio.deleted, [before.segments.single.audioPath]);
    expect(find.text('已删除这一段录音'), findsOneWidget);
  });

  for (final preparing in [false, true]) {
    testWidgets('删除${preparing ? '准备播放' : '播放中'}的录音后停止，迟到回调不重播', (
      tester,
    ) async {
      final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('poemath-record-delete-'),
      );
      final file = File('${directory!.path}/record.wav');
      await tester.runAsync(() => file.writeAsBytes([0, 1]));
      addTearDown(() => directory.delete(recursive: true));
      audio.nextSave = Completer<String>()..complete(file.path);
      await recordSegment(tester);
      if (preparing) prepareAudio = Completer<void>();
      addTearDown(() {
        if (prepareAudio != null && !prepareAudio!.isCompleted) {
          prepareAudio!.complete();
        }
      });
      final playButton = find.widgetWithIcon(
        IconButton,
        Icons.play_circle_outline,
      );
      await tester.ensureVisible(playButton);
      await tester.pumpAndSettle();
      await tester.tap(playButton);
      await waitUntil(
        tester,
        () => playerCalls.contains(preparing ? 'setSourceUrl' : 'resume'),
      );
      final stops = playerCalls.where((call) => call == 'stop').length;
      final deleteButton = find.widgetWithIcon(
        IconButton,
        Icons.delete_outline,
      );
      await tester.ensureVisible(deleteButton);
      await tester.tap(deleteButton);
      await waitUntil(tester, () => audio.deleted.isNotEmpty);
      expect(
        playerCalls.where((call) => call == 'stop').length,
        greaterThan(stops),
      );
      if (preparing) {
        prepareAudio!.complete();
        await waitUntil(
          tester,
          () => playerCalls.where((call) => call == 'stop').length > stops + 1,
        );
        expect(playerCalls, isNot(contains('resume')));
      }
      expect(HiveBoxes.pictureStoryPractice.values.single.segments, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  for (final removedIndex in [0, 1, 2]) {
    testWidgets('删除第 $removedIndex 段后追加，保留顺序且编号连续', (tester) async {
      await recordSegment(tester);
      for (var count = 2; count <= 3; count++) {
        await tester.ensureVisible(find.widgetWithText(FilledButton, '说一说'));
        await tap(tester, '说一说');
        await tap(tester, '说好了');
        await waitUntil(
          tester,
          () =>
              HiveBoxes.pictureStoryPractice.values.single.segments.length ==
              count,
        );
      }
      final original = HiveBoxes.pictureStoryPractice.values.single.segments;
      final recordId = HiveBoxes.pictureStoryPractice.values.single.id;
      final answerSection = find.byKey(
        ValueKey('picture-story-practice-answer-$recordId-free-narration'),
      );
      await tester.ensureVisible(answerSection);
      await tester.pumpAndSettle();
      final button = find
          .descendant(
            of: answerSection,
            matching: find.widgetWithIcon(IconButton, Icons.delete_outline),
          )
          .at(removedIndex);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await waitUntil(tester, () => audio.deleted.length == 1);
      await tester.ensureVisible(find.widgetWithText(FilledButton, '说一说'));
      await tap(tester, '说一说');
      await tap(tester, '说好了');
      await waitUntil(
        tester,
        () => HiveBoxes.pictureStoryPractice.values.single.segments.length == 3,
      );
      final saved = HiveBoxes.pictureStoryPractice.values.single;
      expect(saved.segments.map((s) => s.position), [0, 1, 2]);
      expect(saved.segments.take(2).map((s) => s.id), [
        for (var i = 0; i < 3; i++)
          if (i != removedIndex) original[i].id,
      ]);
      expect(audio.deleted, [original[removedIndex].audioPath]);
    });
  }

  testWidgets('删除保存等待时退到后台不回写旧片段，离页后可完成清理', (tester) async {
    await recordSegment(tester);
    final path =
        HiveBoxes.pictureStoryPractice.values.single.segments.single.audioPath;
    final held = Completer<void>();
    repository.nextSave = held;
    final button = find.widgetWithIcon(IconButton, Icons.delete_outline);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pump();
    await background(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    held.complete();
    await waitUntil(tester, () => audio.deleted.isNotEmpty);
    expect(HiveBoxes.pictureStoryPractice.values.single.segments, isEmpty);
    expect(audio.deleted, [path]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记录删除成功但音频清理失败时不恢复错误引用', (tester) async {
    await recordSegment(tester);
    audio.failDelete = true;
    final button = find.widgetWithIcon(IconButton, Icons.delete_outline);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await waitUntil(
      tester,
      () => find.text('片段已删除，但录音文件清理失败').evaluate().isNotEmpty,
    );
    expect(HiveBoxes.pictureStoryPractice.values.single.segments, isEmpty);
    expect(find.text('已删除这一段录音'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
