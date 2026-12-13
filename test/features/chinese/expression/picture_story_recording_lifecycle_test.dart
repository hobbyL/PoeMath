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
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/llm_runtime_providers.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/features/chinese/expression/picture_story_audio_service.dart';
import 'package:poemath/features/chinese/expression/picture_story_practice_page.dart';
import 'package:poemath/features/chinese/expression/providers/picture_story_providers.dart';

import '../../../helpers/pet_collection_test_support.dart';
import '../../../helpers/hive_test_helper.dart';
import '../../../helpers/parent_access_test_helper.dart';
import '../../../helpers/picture_story_fixture.dart';
import '../../../helpers/picture_story_feedback_fixture.dart';
import '../../../helpers/recording_learning_activity_repository.dart';
import '../../../helpers/app_feedback_test_host.dart';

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
  bool failHeldSave = false;
  int completedSaves = 0;
  bool failAiSave = false;
  final held = <Completer<void>>[];
  final writes = <Future<void>>[];
  @override
  Future<void> save(
    PictureStoryPracticeRecord record, {
    void Function()? check,
  }) {
    final completion = Completer<void>();
    final snapshot = record.copy();
    if (snapshot.status == 'completed') completedSaves++;
    final pending = nextSave;
    nextSave = null;
    final fail = pending != null && failHeldSave;
    if (pending != null) held.add(pending);
    final saving = ioZone.run<Future<void>>(() async {
      try {
        await pending?.future;
        if (fail) throw StateError('synthetic delayed write failure');
        if (failAiSave && snapshot.feedbackJson.contains('"vision"')) {
          throw StateError('synthetic AI feedback write failure');
        }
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
    for (var attempt = 0; attempt < 50 && !ready(); attempt++) {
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
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '完成练习',
            ),
          )
          .onPressed,
      isNotNull,
    );
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == '完成练习',
      ),
    );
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
    expect(find.text('第 1 段 · 1 秒 · 对应问题 1'), findsOneWidget);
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
    expect(find.byType(TextField), findsOneWidget);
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

  Future<void> recordSegment(
    WidgetTester tester, {
    http.Client? client,
    SettingsRepository? settings,
    bool guided = false,
  }) async {
    await mount(tester, client: client, settings: settings);
    if (!guided) {
      await tester.tap(find.text('自由讲述'));
      await tester.pumpAndSettle();
    }
    await tap(tester, '说一说');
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
  }

  testWidgets('逐题录音保留题号，未回答问题可返回补充', (tester) async {
    await recordSegment(tester, guided: true);
    final saved = HiveBoxes.pictureStoryPractice.values.single;
    expect(saved.segments.single.questionIndex, 0);
    expect(find.text('已单独回答 1/2 题'), findsOneWidget);
    await tester.tap(find.text('下一问'));
    await tester.pump();
    expect(find.text('这道题还没有单独关联的回答。'), findsOneWidget);
    await tester.tap(
      find
          .byWidgetPredicate(
            (widget) => widget is IconButton && widget.tooltip == '完成练习',
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('还有 1 道题没有单独关联的回答。'), findsOneWidget);
    await tester.tap(find.text('返回补充'));
    await tester.pumpAndSettle();
    expect(HiveBoxes.pictureStoryPractice.values.single.status, 'draft');
    expect(repository.completedSaves, 0);

    await tester.tap(find.byTooltip('完成练习').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('仍然完成'));
    await waitUntil(tester, () => find.text('练习已完成').evaluate().isNotEmpty);
    expect(HiveBoxes.pictureStoryPractice.values.single.status, 'completed');
    expect(
      HiveBoxes
          .pictureStoryPractice
          .values
          .single
          .segments
          .single
          .questionIndex,
      0,
    );
  });

  testWidgets('追加录音准备、录制和识别时禁用两个完成入口，识别完成后恢复', (tester) async {
    await recordSegment(tester);
    final completionButtons = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '完成练习',
    );
    final complete = tester
        .widget<IconButton>(completionButtons.first)
        .onPressed!;
    void expectCompletionEnabled(bool enabled) {
      final buttons = tester.widgetList<IconButton>(completionButtons);
      expect(buttons, hasLength(2));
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

  testWidgets('完成后留在已保存的反馈，重复点击只完成一次，缺录音保留文字', (tester) async {
    await tester.runAsync(
      () => selectPetForTest(PetCollectionRepository(), 'tiger'),
    );
    await recordSegment(tester);
    final complete = tester
        .widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.check_outlined),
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
    expect(repository.completedSaves, 2);
    expect(
      activityRepository.records.values.single.activityType,
      'pictureStoryExpression',
    );
    expect(feedback['source'], 'unavailable');
    expect(feedback['achievementStatus'], 'pending');
    expect(find.text('待评估'), findsOneWidget);
    expect(find.text('本次未获得 AI 点评'), findsOneWidget);
    expect(find.text(feedback['suggestion'] as String), findsOneWidget);
    expect(find.text('孩子的表达'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('第 1 段录音'));
    await waitUntil(
      tester,
      () => find.text('录音文件已清理，文字记录仍然保留').evaluate().isNotEmpty,
    );
    await background(tester);
    await foreground(tester);
    expect(find.text('练习已完成'), findsOneWidget);
    expect(repository.completedSaves, 2);
  });

  testWidgets('主动清空转写文字后不能完成或请求点评，录音仍保留', (tester) async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('', 500);
    });
    addTearDown(client.close);
    await recordSegment(tester, client: client);
    expect(find.text('5 字'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await waitUntil(
      tester,
      () => HiveBoxes.pictureStoryPractice.values.single.answerText.isEmpty,
    );
    expect(find.text('0 字'), findsOneWidget);
    await tester.tap(find.byTooltip('完成练习').first);
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('请填写有意义的表达文字，不能只输入空白或标点。'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('请填写有意义的表达文字，不能只输入空白或标点。'), findsOneWidget);
    final saved = HiveBoxes.pictureStoryPractice.values.single;
    expect(saved.status, 'draft');
    expect(saved.segments.single.answerText, '');
    expect(saved.segments.single.transcript, '孩子的表达');
    expect(saved.segments.single.audioPath, isNotEmpty);
    expect(requests, 0);
  });

  testWidgets('实时识别、最终转写和手动修改同步更新字数，保存原转写', (tester) async {
    await mount(tester);
    await tap(tester, '说一说');
    speeches.single.partials.add('小猫\n看书。');
    await tester.pump();
    expect(find.text('5 字'), findsOneWidget);
    await tap(tester, '说好了');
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
    await recordSegment(tester);
    final pending = Completer<void>();
    repository.nextSave = pending;
    repository.failHeldSave = true;
    await tester.tap(find.byTooltip('完成练习').first);
    await tester.pump();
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
    await recordSegment(tester);
    final pending = Completer<void>();
    repository.nextSave = pending;
    await tester.tap(find.byTooltip('完成练习').first);
    await tester.pump();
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

  testWidgets('家长锁定时练习反馈仍保存成功备用模型，下次直接读取已成功的选择', (tester) async {
    final settings = SettingsRepository();
    await tester.runAsync(() async {
      await unlockParentForTesting();
      for (final (id, model) in [
        ('bad', 'gpt-4o-bad'),
        ('good', 'gpt-4o-mini'),
      ]) {
        await settings.saveLlmProviderConfig(
          id: id,
          name: id,
          baseUrl: 'https://$id.example.com/v1',
          model: model,
          apiKey: 'synthetic-$id-key',
        );
      }
      await settings.setScenarioSelection(
        LlmScenario.assistant,
        providerId: 'bad',
        model: 'gpt-4o-bad',
      );
      await settings.setScenarioSelection(
        LlmScenario.pictureStoryFeedback,
        providerId: 'bad',
        model: 'gpt-4o-bad',
      );
      lockParentForTesting();
    });
    final requests = <(String, String)>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      requests.add((request.url.host, body['model'] as String));
      if (request.url.host == 'bad.example.com') return http.Response('', 503);
      return http.Response.bytes(
        utf8.encode(pictureStoryFeedbackResponse()),
        200,
      );
    });
    addTearDown(client.close);
    await recordSegment(tester, client: client, settings: settings);
    await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
    await waitUntil(
      tester,
      () => find.text('你说清了地点。再补充一个动作。').evaluate().isNotEmpty,
    );
    expect(find.text('你说清了地点。再补充一个动作。'), findsOneWidget);
    expect(ParentAccessService.instance.isUnlocked, isFalse);
    expect(requests, [
      ('bad.example.com', 'gpt-4o-bad'),
      ('good.example.com', 'gpt-4o-mini'),
    ]);
    expect(settings.llmActiveProviderId, 'bad');
    expect(settings.providerIdForScenario(LlmScenario.assistant), 'bad');
    expect(
      settings.providerIdForScenario(LlmScenario.pictureStoryFeedback),
      'good',
    );
    expect(
      settings.modelForScenario(LlmScenario.pictureStoryFeedback),
      'gpt-4o-mini',
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PictureStoryPracticePage)),
    );
    expect(container.read(llmSelectionVersionProvider), 1);
    final next = await tester.runAsync(
      () => settings.readLlmConfigForScenario(LlmScenario.pictureStoryFeedback),
    );
    expect(next!.selection!.providerId, 'good');
    expect(next.model, 'gpt-4o-mini');
  });

  for (final failSave in [false, true]) {
    testWidgets('完成结果仅展示成功保存的反馈（AI保存失败：$failSave）', (tester) async {
      repository.failAiSave = failSave;
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(
          pictureStoryFeedbackResponse(),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      await recordSegment(tester, client: client);
      await tester.runAsync(() => tester.tap(find.byTooltip('完成练习').first));
      await waitUntil(
        tester,
        () =>
            find.text('练习已完成').evaluate().isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      final saved = HiveBoxes.pictureStoryPractice.values.single;
      expect(requests, 1);
      expect(
        find.text('你说清了地点。再补充一个动作。'),
        failSave ? findsNothing : findsOneWidget,
      );
      expect(
        (jsonDecode(saved.feedbackJson) as Map)['source'],
        failSave ? 'unavailable' : 'vision',
      );
      expect(
        (jsonDecode(saved.feedbackJson) as Map)['achievementStatus'],
        failSave ? 'pending' : 'notMet',
      );
      if (failSave) {
        expect(find.text('表达已保存，AI 点评未能保存，可稍后重试。'), findsOneWidget);
        expect(find.text('本次未获得 AI 点评'), findsOneWidget);
        expect(find.text('待评估'), findsOneWidget);
      } else {
        expect(find.text('未达标'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '再讲一遍'))
              .onPressed,
          isNotNull,
        );
      }
    });
  }
  testWidgets('删除片段保存失败保留文本和音频，重试成功才删除', (tester) async {
    await recordSegment(tester);
    final before = HiveBoxes.pictureStoryPractice.values.single.copy();
    final held = Completer<void>();
    repository.nextSave = held;
    repository.failHeldSave = true;
    final button = find.byTooltip('删除这段');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(of: button, matching: find.byType(IconButton)),
          )
          .onPressed,
      isNull,
    );
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
    expect(audio.deleted, isEmpty);
    held.complete();
    await waitUntil(
      tester,
      () =>
          tester
              .widget<IconButton>(
                find.ancestor(of: button, matching: find.byType(IconButton)),
              )
              .onPressed !=
          null,
    );
    expect(
      HiveBoxes.pictureStoryPractice.values.single.segmentsJson,
      before.segmentsJson,
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '孩子的表达',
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
      await tester.ensureVisible(find.byIcon(Icons.play_circle_outline));
      await tester.tap(find.byIcon(Icons.play_circle_outline));
      await waitUntil(
        tester,
        () => playerCalls.contains(preparing ? 'setSourceUrl' : 'resume'),
      );
      final stops = playerCalls.where((call) => call == 'stop').length;
      await tester.tap(find.byTooltip('删除这段'));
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
      final button = find.byTooltip('删除这段').at(removedIndex);
      await tester.ensureVisible(button);
      await tester.pump();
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
    await tester.ensureVisible(find.byTooltip('删除这段'));
    await tester.tap(find.byTooltip('删除这段'));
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
    await tester.ensureVisible(find.byTooltip('删除这段'));
    await tester.tap(find.byTooltip('删除这段'));
    await waitUntil(
      tester,
      () => find.text('片段已删除，但录音文件清理失败').evaluate().isNotEmpty,
    );
    expect(HiveBoxes.pictureStoryPractice.values.single.segments, isEmpty);
    expect(find.text('已删除这一段录音'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
